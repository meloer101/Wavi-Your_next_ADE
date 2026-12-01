// Electron glue for dispatch (PRD F21): the `wavi` command on every agent's PATH, its requests relayed to the window
// that owns the calling session, and messages delivered into a session through its agent's own channel (§6.14).
import { app, ipcMain, type WebContents } from 'electron'
import { createHash, randomBytes } from 'node:crypto'
import { chmodSync, lstatSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { shellQuote } from '@shared/agent-launch'
import {
  canLead,
  DISPATCH_IPC,
  leaderLaunchArgs,
  parseDeliverRequest,
  reportChannelOf,
  systemPromptArgs,
  WAVI_LEADER_PROMPT,
  WAVI_SYSTEM_PROMPT,
  type DeliverResult,
  type DispatchAgent
} from '@shared/dispatch'
import { executableOnPath, userLoginPath } from '../agents-installed'
import { setDispatchHookHandler } from '../hooks'
import { getSettings } from '../settings'
import { DispatchBroker } from './broker'
import { codexQueue, PiInbox, writeInbox } from './deliver'
import { InboxStore } from './inbox-store'
import { codexLeaderSandboxArgs, leaderCheck } from './leader'
import { parseInbox, WaviRequests } from './requests'

let ownerOf: (sessionId: string) => WebContents | null = () => null

const broker = new DispatchBroker<WebContents>({
  ownerOf: (sessionId) => ownerOf(sessionId),
  send: (owner, request) => {
    if (!owner.isDestroyed()) owner.send(DISPATCH_IPC.request, request)
  },
  store: new InboxStore(() => join(app.getPath('userData'), 'dispatch', 'inboxes.json'))
})

/** src/main/pty: the session's process ended, or its id is spawned again. */
export function forgetInbox(sessionId: string): void {
  broker.forgetInbox(sessionId)
}

/** src/main/pty: what the pty daemon still runs when the app connects to it; the other inboxes are of ended sessions. */
export function keepInboxesOf(listed: readonly { id: string; exit?: unknown }[]): void {
  broker.keepInboxes(listed)
}

const piInbox = new PiInbox()

let requests: WaviRequests | null = null
let binDir: string | null = null
let wrapper: string | null = null

/** A random secret per profile, kept across runs, that the per-session tokens are derived from. */
function profileSecret(dir: string): string {
  const file = join(dir, 'secret')
  try {
    const kept = readFileSync(file, 'utf8').trim()
    if (/^[a-f0-9]{64}$/.test(kept)) return kept
  } catch {
    // Made below.
  }
  const secret = randomBytes(32).toString('hex')
  mkdirSync(dir, { recursive: true, mode: 0o700 })
  writeFileSync(file, secret, { mode: 0o600 })
  chmodSync(file, 0o600)
  return secret
}

/**
 * `<userData>/bin/wavi`: Wavi's own binary run as Node on out/main/wavi-cli.js — the same paths in dev, in the linked
 * app and packaged. (Re)written when missing or different; the folder holds nothing else, so putting it first on PATH
 * shadows nothing of the user's.
 */
function writeWrapper(dir: string): string {
  const path = join(dir, 'wavi')
  const content = [
    '#!/bin/sh',
    "# Wavi's dispatch command (PRD F21), written by Wavi for its own sessions.",
    `ELECTRON_RUN_AS_NODE=1 exec ${shellQuote(process.execPath)} ${shellQuote(join(__dirname, 'wavi-cli.js'))} "$@"`,
    ''
  ].join('\n')
  let current = ''
  try {
    current = readFileSync(path, 'utf8')
  } catch {
    // Written below.
  }
  if (current !== content) {
    mkdirSync(dir, { recursive: true, mode: 0o700 })
    writeFileSync(path, content, { mode: 0o700 })
  }
  chmodSync(path, 0o700)
  return path
}

/**
 * `/private/tmp/wavi-<uid>-<profile>`: writable from Codex's default sandbox (§6.14 v1.104), one per Wavi profile. A
 * folder of that name someone else owns (made first by another user) is not used: a fresh name of our own instead.
 */
function requestsRoot(userData: string): string {
  const profile = createHash('sha256').update(userData).digest('hex').slice(0, 10)
  const base = process.platform === 'darwin' ? '/private/tmp' : app.getPath('temp')
  const uid = process.getuid?.() ?? 0
  const root = join(base, `wavi-${uid}-${profile}`)
  try {
    if (lstatSync(root).uid !== uid || !lstatSync(root).isDirectory()) return `${root}-${randomBytes(6).toString('hex')}`
  } catch {
    // Not there yet: ours to make.
  }
  return root
}

export interface DispatchLaunch {
  /** WAVI_DIR / WAVI_TOKEN / WAVI_BIN for the PTY. */
  env: Record<string, string>
  /** Put first on PATH inside the login shell's script (PRD F21 注入: the user's rc files would push it back otherwise). */
  pathPrefix: string
  /** The one-line system prompt for this launch, for the CLIs that take one; none for a dispatched session (its brief says it). */
  extraArgs: string[]
}

/** What an agent launch adds for dispatch; null when the user turned it off (设置 · 自动化 · 派活) or it is not ready. */
export async function dispatchLaunchFor(sessionId: string, agent: DispatchAgent, options: { child: boolean; leader?: boolean }): Promise<DispatchLaunch | null> {
  if (!getSettings().dispatch.tools || !requests || !binDir || !wrapper) return null
  const session = await requests.ensureSession(sessionId).catch((error: unknown) => {
    console.error('[dispatch] could not make the session folder:', error)
    return null
  })
  if (!session) return null
  return {
    env: { WAVI_DIR: session.dir, WAVI_TOKEN: session.token, WAVI_BIN: wrapper },
    pathPrefix: binDir,
    extraArgs: options.child ? [] : (systemPromptArgs(agent, options.leader && canLead(agent) ? `${WAVI_SYSTEM_PROMPT}\n\n${WAVI_LEADER_PROMPT}` : WAVI_SYSTEM_PROMPT) ?? [])
  }
}

/**
 * A leader session's own launch (PRD F21 v1.198 · 不改代码, v1.209), with or without dispatch: 自动, without its editing
 * tools (Claude) or in a read-only profile (Codex); a write from its shell is Claude's auto classifier's or Codex's
 * reviewer's to judge (measured for Claude: let through, §6.14 v1.209). Its WAVI_DIR stays writable for `wavi` when dispatch is on; a Codex leader whose
 * config.toml sets `sandbox_mode` is read-only throughout (`codexLeaderSandboxArgs`). Empty for any other launch.
 */
export async function leaderArgsFor(agent: DispatchAgent, leader: boolean, dispatch: DispatchLaunch | null): Promise<string[]> {
  if (!leader || !canLead(agent)) return []
  const args = leaderLaunchArgs(agent, dispatch?.env.WAVI_DIR ?? null)
  return agent === 'codex' ? [...args, ...codexLeaderSandboxArgs(await leaderCheck())] : args
}

/** A GUI session's own input (PRD F23): null when the session is not one; else whether the message went in. */
let guiDelivery: (sessionId: string, text: string) => Promise<boolean> | null = () => null

/** src/main/gui: reports go into a GUI session as a user message over its protocol (queued while a turn runs). */
export function setGuiDelivery(deliverToGui: (sessionId: string, text: string) => Promise<boolean> | null): void {
  guiDelivery = deliverToGui
}

async function deliver(raw: unknown, sender: WebContents): Promise<DeliverResult> {
  const request = parseDeliverRequest(raw)
  if (!request || ownerOf(request.sessionId) !== sender) return 'failed'
  // A GUI session has no inbox, queue command or terminal to type into: its driver takes the message (PRD F21 / F23).
  const gui = guiDelivery(request.sessionId, request.text)
  if (gui) return (await gui) ? 'delivered' : 'failed'
  switch (reportChannelOf(request.agent)) {
    case 'claude-inbox': {
      const inbox = broker.inboxOf(request.sessionId)
      if (!inbox) return 'no-channel'
      return (await writeInbox(inbox, request.text)) ? 'delivered' : 'failed'
    }
    case 'codex-queue': {
      if (!request.agentSessionId) return 'no-channel'
      const path = await userLoginPath()
      const codex = path ? executableOnPath(path, 'codex') : null
      if (!path || !codex) return 'no-channel'
      return (await codexQueue(codex, path, request.agentSessionId, request.text)) ? 'delivered' : 'failed'
    }
    case 'pi-extension':
      return piInbox.put(request.sessionId, request.text) ? 'delivered' : 'no-channel'
    default:
      return 'no-channel'
  }
}

/** `owner`: the window a session's PTY belongs to (any agent, hooks or not). */
export function registerDispatchHandlers(owner: (sessionId: string) => WebContents | null): void {
  ownerOf = owner
  const userData = app.getPath('userData')
  try {
    binDir = join(userData, 'bin')
    wrapper = writeWrapper(binDir)
    requests = new WaviRequests({ root: requestsRoot(userData), secret: profileSecret(join(userData, 'dispatch')), handle: (call) => broker.call(call) })
    void requests.start().catch((error: unknown) => {
      console.error('[dispatch] could not watch the wavi requests:', error)
      requests = null
    })
  } catch (error) {
    console.error('[dispatch] could not set up wavi:', error)
    requests = null
  }
  setDispatchHookHandler(async (request) => {
    if (request.event === 'WaviInbox') {
      const inbox = parseInbox(request.payload)
      if (inbox) broker.setInbox(request.sessionId, inbox)
    }
    if (request.event === 'WaviMessages' && request.agent === 'pi') return JSON.stringify({ messages: piInbox.take(request.sessionId) })
    return ''
  })
  ipcMain.on(DISPATCH_IPC.reply, (event, callId: unknown, result: unknown) => {
    if (typeof callId === 'string' && callId.length <= 64) broker.answer(event.sender, callId, result)
  })
  ipcMain.handle(DISPATCH_IPC.deliver, (event, raw: unknown) => deliver(raw, event.sender))
  ipcMain.handle(DISPATCH_IPC.leaderCheck, () => leaderCheck())
  app.on('will-quit', () => requests?.stop())
}
