// Between a `wavi` request (requests.ts) and the window that owns the calling session (PRD F21): each call gets an id,
// goes to that window, and its answer comes back within `wavi`'s wait. Nothing here waits for the user — `wavi run`
// answers at once and the user's 开始 / 拒绝 reaches the agent later as a message. Also remembers each Claude session's
// cross-session inbox, which `wavi` and the SessionStart hook report, on disk too (inbox-store.ts): the session may
// outlive this app run. No Electron here (index.ts wires it).
import { randomBytes } from 'node:crypto'
import { parseWaviResult, responseMsFor, waviFail, type DispatchRequest, type WaviResult } from '@shared/dispatch'
import type { InboxStore } from './inbox-store'
import type { Inbox, WaviCall } from './requests'

/**
 * Hook-socket events src/main/dispatch answers: Claude's SessionStart hook reports its inbox (resources/hooks/tr-hook.sh);
 * Wavi's Pi extension asks for the messages waiting for its session (resources/hooks/wavi-pi.js).
 */
export const DISPATCH_EVENTS = ['WaviInbox', 'WaviMessages'] as const
export const isDispatchEvent = (event: string): boolean => (DISPATCH_EVENTS as readonly string[]).includes(event)

/** Under `wavi`'s own wait (`responseMsFor`), so its answer is ours, not its timeout. */
const ANSWER_SLACK_MS = 700
const DEADLINE_MARGIN_MS = 300

export interface BrokerOptions<O> {
  /** The window that shows the session; null when none does (the call then says Wavi is unavailable). */
  ownerOf: (sessionId: string) => O | null
  send: (owner: O, request: DispatchRequest) => void
  answerMs?: number
  /** Keeps the inboxes across app runs; without it they live as long as this object. */
  store?: InboxStore
}

interface Call<O> {
  owner: O
  resolve: (result: WaviResult) => void
}

export class DispatchBroker<O> {
  private readonly calls = new Map<string, Call<O>>()
  private readonly kept = new Map<string, Inbox>()
  /** Whether what was saved is in `kept`; until then nothing is written over the file. */
  private read = false

  constructor(private readonly options: BrokerOptions<O>) {}

  /**
   * Read on first use, which is after main has settled the profile's folder, and again at the next use when the file
   * could not be read; what was reported meanwhile wins over what it holds.
   */
  private get inboxes(): Map<string, Inbox> {
    if (!this.read && this.options.store) {
      const saved = this.options.store.load()
      if (saved) {
        for (const [id, inbox] of saved) if (!this.kept.has(id)) this.kept.set(id, inbox)
        this.read = true
      }
    }
    return this.kept
  }

  /** Claude's cross-session inbox of this session, as `wavi` or its SessionStart hook reported it. */
  inboxOf(sessionId: string): Inbox | undefined {
    return this.inboxes.get(sessionId)
  }

  setInbox(sessionId: string, inbox: Inbox): void {
    const kept = this.inboxes.get(sessionId)
    // Every `wavi` call brings it again: only a change is written.
    if (kept?.socket === inbox.socket && kept.token === inbox.token) return
    this.inboxes.set(sessionId, inbox)
    this.save()
  }

  /** The session's process ended, or a new one takes its id: the inbox was the old one's. */
  forgetInbox(sessionId: string): void {
    if (this.inboxes.delete(sessionId)) this.save()
  }

  /** Forgets every session but those the host lists with a process still running (`exit` set: it has ended). */
  keepInboxes(listed: readonly { id: string; exit?: unknown }[]): void {
    const keep = new Set(listed.filter((s) => !s.exit).map((s) => s.id))
    const gone = [...this.inboxes.keys()].filter((id) => !keep.has(id))
    if (gone.length === 0) return
    for (const id of gone) this.inboxes.delete(id)
    this.save()
  }

  private save(): void {
    if (this.read) this.options.store?.save(this.kept)
  }

  call({ sessionId, command, inbox }: WaviCall): Promise<WaviResult> {
    if (inbox) this.setInbox(sessionId, inbox)
    const owner = this.options.ownerOf(sessionId)
    if (owner === null) return Promise.resolve(waviFail('wavi_unavailable', 'No Wavi window has this session open right now. Try again later, or ask the user.'))
    const callId = randomBytes(12).toString('hex')
    const answerMs = this.options.answerMs ?? responseMsFor(command) - ANSWER_SLACK_MS
    // A little before our own timeout, so the window stops before we tell `wavi` it did not answer.
    const deadline = Date.now() + answerMs - DEADLINE_MARGIN_MS
    return new Promise<WaviResult>((resolve) => {
      const timer = setTimeout(() => {
        this.calls.delete(callId)
        resolve(waviFail('wavi_unavailable', 'Wavi did not answer in time; nothing was done. Try again in a moment.'))
      }, answerMs)
      this.calls.set(callId, {
        owner,
        resolve: (result) => {
          clearTimeout(timer)
          resolve(result)
        }
      })
      this.options.send(owner, { callId, sessionId, command, deadline })
    })
  }

  /** The window's answer to a request it was sent; ignored unless it comes from the window that was asked. */
  answer(owner: O, callId: string, raw: unknown): void {
    const call = this.calls.get(callId)
    if (!call || call.owner !== owner) return
    this.calls.delete(callId)
    call.resolve(parseWaviResult(raw) ?? waviFail('failed', 'Wavi gave an answer it could not read.'))
  }
}
