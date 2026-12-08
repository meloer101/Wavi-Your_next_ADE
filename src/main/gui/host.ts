// GUI sessions in main (PRD F23): one `GuiSession` per session id holds the agent's process (through a `PipeLink`),
// its protocol driver, the `GuiState` the renderer draws (folded with `applyGuiEvent`), the queue of messages sent
// while a turn runs, and the window that owns it. Events go to that window batched per session. `open` starts the
// agent, reattaches to one the pty daemon kept running (replaying its kept lines), or resumes an earlier conversation;
// history the process no longer has is rebuilt from the agent's transcript. Electron-free: index.ts wires it.

import type { AgentEvent } from '@shared/agent-events'
import { agentName, type CliAgent } from '@shared/agents'
import { AGENT_GUI, launchPermissionOf } from '@shared/gui-agents'
import { sameContext, type ContextUsage } from '@shared/session-meta'
import { applyGuiEvent, picksOf, emptyGuiState, GUI_IPC, guiCanEdit, guiCanRewindFiles, type GuiAnswer, type GuiBranch, type GuiRewindInfo, type GuiRewindScope, type GuiConfigOption, type GuiEvent, type GuiLaunch, type GuiOpenResult, type GuiPermission, type GuiPrompt, type GuiProtocol, type GuiSendResult, type GuiState } from '@shared/gui-chat'
import type { ChatItem, KeepImage } from '@shared/transcript-chat'
import type { WorkflowRun } from '@shared/workflow-run'
import type { PipeAttach, PipeHandlers, PipeLink } from '../pty/pipes'
import type { PipeExit } from '../../pty-host/pipe-host'
import { createAcpDriver } from './acp-driver'
import { createClaudeDriver } from './claude-driver'
import { createCodexDriver } from './codex-driver'
import { createPiDriver } from './pi-driver'
import { isRec, type DriverIO, type GuiDriver, type ImageBlock } from './driver'
import { cleanTitle } from '../hooks/agent-title'
import { exitReason } from './launch'
import { createGuiStatusTracker, toolInputOf, type GuiStatusTracker } from './status'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    closed: '会话已关闭',
    startFailed: (binary: string, why: string) => `没能启动 ${binary}：${why}`,
    exited: '智能体已经退出了',
    sendFailed: '没能发给智能体',
    noSession: '会话不存在',
    cantEdit: '这个会话不能改之前的消息',
    cantRewind: '这个会话不能回退',
    codeRewound: (why: string) => `代码已回退，对话没有：${why}`,
    stopFirst: '先停止这一轮再改',
    noMessage: '找不到这条消息',
    notInTranscript: '对话记录里找不到这条消息'
  },
  en: {
    closed: 'The session is closed',
    startFailed: (binary: string, why: string) => `Couldn't start ${binary}: ${why}`,
    exited: 'The agent has exited',
    sendFailed: "Couldn't send it to the agent",
    noSession: "The session doesn't exist",
    cantEdit: "Earlier messages can't be edited in this session",
    cantRewind: "This session can't go back",
    codeRewound: (why: string) => `The code went back, the conversation did not: ${why}`,
    stopFirst: 'Stop this turn before editing',
    noMessage: "Can't find this message",
    notInTranscript: "Can't find this message in the transcript"
  }
})

/** PRD F23: an agent idle this long is released (its process killed); the session stays and wakes on the next action. */
export const GUI_IDLE_RELEASE_MS = 60 * 60 * 1000
/** A wake waits this long at most for the released process to exit. */
const PROCESS_GONE_CAP_MS = 15_000

export interface GuiOwner {
  isDestroyed(): boolean
  send(channel: string, payload: unknown): void
}

export interface PreparedLaunch {
  command: string
  args: string[]
  env: Record<string, string>
  baseEnv?: Record<string, string>
  /** The binary, named in failure reasons. */
  binary: string
  /**
   * Claude's hooks will not reach this app (none could be prepared, or they go to a pty daemon that does not host
   * this process): its status is derived from the stream, as for the agents without hooks.
   */
  synthStatus?: boolean
}

export interface GuiHostDeps<O extends GuiOwner> {
  link(): PipeLink
  /** The process for a launch (hooks, dispatch, argv). Throws an Error whose message is shown to the user. */
  prepare(launch: GuiLaunch, owner: O, resume: string | undefined): Promise<PreparedLaunch>
  /** The earlier conversation `agentSessionId` names, from the agent's transcript; null when there is none. */
  history(agent: CliAgent, cwd: string, agentSessionId: string): Promise<ChatItem[] | null>
  /**
   * An edit of the prompt `messageId` (Claude): the message to resume up to (`--resume-session-at`), null when it is the
   * conversation's first message, undefined when the transcript has no such prompt.
   */
  resumePoint(agent: CliAgent, cwd: string, agentSessionId: string, messageId: string): Promise<string | null | undefined>
  /** Figma 90G′: the edited messages and their earlier versions, from the transcript (Claude). */
  branches?(agent: CliAgent, cwd: string, agentSessionId: string): Promise<GuiBranch[]>
  /**
   * Status for the session's owner: everything for the agents without hooks (and a Claude whose hooks do not reach the
   * app, PreparedLaunch.synthStatus), start and exit for Claude (PRD §3.1); the agent's own title (`agent-title`) for
   * the agents that report one over their protocol (Codex, ACP; Claude's is read from its transcript after hooks).
   */
  status(sessionId: string, agent: CliAgent, events: AgentEvent[], owner: O | null): void
  /**
   * Reattached to a process that kept running: its hooks reach this owner again. `hooks`: what the pty daemon
   * answered while no app was attached (its `HookJournalEntry`s), for Claude's status to catch up.
   */
  adopted(sessionId: string, agent: CliAgent, owner: O, hooks: readonly unknown[]): void
  /** The process ended or was stopped. */
  ended(sessionId: string, agent: CliAgent): void
  /**
   * An idle agent is about to be killed (PRD F23) and the session goes on: hooks stop reaching it first, because the
   * killed `claude -p` still runs its SessionEnd hook (reason "other"), which would show the session as exited. The next
   * wake's `prepare` attaches it again.
   */
  released?(sessionId: string, agent: CliAgent): void
  /**
   * What the session waits on now (PRD F22 v1.220 ①): its whole open set, each time it changes — a prompt asked, one
   * answered or withdrawn, a turn ending. The phone answers these with the same GuiAnswer as the desktop card.
   */
  prompts?(sessionId: string, prompts: readonly GuiPrompt[]): void
  image(path: string): Promise<ImageBlock | null>
  /** Keeps a message's inline pictures as files (Figma 71A); without it the chat draws none of them. */
  keepImage?: KeepImage
  clientVersion: string
  /** How long a session's agent may sit idle before it is released (default GUI_IDLE_RELEASE_MS; tests set a short one). */
  idleReleaseMs?: number
  /** Events of a session are sent together at most this often (default 16 ms). */
  batchMs?: number
}

class GuiSession<O extends GuiOwner> {
  state: GuiState = emptyGuiState()
  owner: O | null
  agentSessionId: string | undefined
  exited = false
  /**
   * Its agent was released after sitting idle (PRD F23): the process is gone but the session is not ended, and its state
   * stays to be drawn. The host wakes it (a replacement session on the same conversation) before anything needs the agent.
   */
  dormant = false
  /** The last window that owned it (maybe destroyed): a wake with no window still hands `prepare` an owner. */
  lastOwner: O
  private idleTimer: NodeJS.Timeout | null = null
  /** The agent process's id, to see when a released one is really gone. */
  private pid: number | undefined
  private endedReported = false
  private readyWaiters: ((ready: boolean) => void)[] = []
  private stopped = false
  private ready = false
  private driver!: GuiDriver
  private readonly protocol: GuiProtocol
  private tracker: GuiStatusTracker = createGuiStatusTracker()
  private pending: GuiEvent[] = []
  private timer: NodeJS.Timeout | null = null
  /** The driver's item indexes → indexes in `state.items` (history from a transcript sits before them). */
  private readonly indexes = new Map<number, number>()
  /** While a reattached session's kept lines are read back: items wait here, status is not sent. */
  private replay: { items: { index: number; item: ChatItem }[] } | null = null
  /** The prompts last handed to `deps.prompts` (by reference: the state's array changes only when the set does). */
  private reportedPrompts: readonly GuiPrompt[] = []
  /** Live lines that arrive before the kept ones are read; and the last line number handled. */
  private early: { line: string; seq: number }[] | null = null
  private seq = 0
  private attachments = new Map<string, string[]>()
  private queuedSeq = 0
  /** Settles once the launch's picks are applied after the handshake (becomeReady); a message sent while starting waits for it. */
  private picked: Promise<void> = Promise.resolve()
  private initialSent = false
  /** Reattached to a running process: its first message went long ago. */
  private reattached = false
  /** Status is not sent while a replay is folded in (resumeStatus sends where things stand afterwards). */
  private muted = false
  private statusSessionId: string | undefined
  /** False once its agent continued the conversation without replaying it (`session/resume`): a restart keeps the items. */
  replays = true
  private binary: string
  /** A Claude process whose hooks do not reach the app (PreparedLaunch.synthStatus). */
  private hookless = false
  /** The agent's latest name for the conversation; sent again after a replay, which mutes status. */
  private title: string | undefined
  /** The latest context reading (undefined: none yet); sent again after a replay and to a new owner, as the title is. */
  private context: ContextUsage | null | undefined
  /** Claude's workflow runs (PRD F25), the latest list; sent again after a replay and to a new owner, as context is. */
  private workflows: WorkflowRun[] | undefined

  constructor(
    readonly launch: GuiLaunch,
    owner: O,
    private readonly deps: GuiHostDeps<O>,
    /** Restarts this session with another launch-argument permission (GuiHost.relaunch). */
    private readonly onRelaunch: (change: { permission: GuiPermission; plan: boolean }) => Promise<boolean>,
    /**
     * An edit or a restart: the conversation to draw first instead of reading the transcript (what was kept before the
     * edited message; nothing for a restart, whose agent replays it).
     */
    private readonly kept?: readonly ChatItem[]
  ) {
    this.owner = owner
    this.lastOwner = owner
    this.protocol = AGENT_GUI[launch.agent]?.protocol ?? 'acp'
    this.binary = launch.agent
    this.agentSessionId = launch.resumeAgentSessionId
  }

  get id(): string {
    return this.launch.sessionId
  }

  private get synthStatus(): boolean {
    return this.protocol !== 'claude-stream' || this.hookless
  }

  private createDriver(resume: string | undefined, answered?: readonly string[]): GuiDriver {
    const io: DriverIO = {
      write: (message) => !this.exited && this.deps.link().write(this.id, JSON.stringify(message)),
      emit: (events) => this.emit(events),
      ready: () => this.becomeReady(),
      agentSession: (id) => {
        this.agentSessionId = id
        if (!this.replay && (this.ready || this.protocol === 'claude-stream')) this.started()
      },
      turnEnd: (outcome) => {
        // An interrupted Claude turn sends no Stop hook (Claude 2.1.335 under -p): its end comes from here too.
        if (!this.exited && (this.synthStatus || outcome.interrupted)) this.status(this.tracker.turnEnd(outcome))
      },
      fail: (reason) => this.fail(reason),
      title: (raw) => this.named(raw),
      context: (context) => this.measured(context),
      workflows: (runs) => {
        this.workflows = runs
        this.status([{ type: 'workflows', runs }])
      },
      noReplay: () => {
        this.replays = false
      },
      backgroundChanged: () => this.updateIdle(),
      image: (path) => this.deps.image(path),
      relaunch: (change) => this.onRelaunch(change)
    }
    const launchPermission = launchPermissionOf(this.launch.agent)
    const options = {
      cwd: this.launch.cwd,
      clientVersion: this.deps.clientVersion,
      ...(this.launch.permission ? { permission: this.launch.permission } : {}),
      ...(this.launch.plan !== undefined ? { plan: this.launch.plan } : {}),
      ...(launchPermission ? { launchPermission } : {}),
      ...(resume ? { resume } : {}),
      ...(this.launch.model ? { model: this.launch.model } : {}),
      ...(answered && answered.length > 0 ? { answered: new Set(answered) } : {}),
      ...(this.deps.keepImage ? { keepImage: this.deps.keepImage } : {})
    }
    if (this.protocol === 'claude-stream') return createClaudeDriver(io, options)
    if (this.protocol === 'codex-app-server') return createCodexDriver(io, options)
    if (this.protocol === 'pi-rpc') return createPiDriver(io, options)
    return createAcpDriver(io, { ...options, label: agentName(this.launch.agent) })
  }

  private handlers(): PipeHandlers {
    return {
      line: (line, seq) => {
        if (this.early) {
          this.early.push({ line, seq })
          return
        }
        this.take(line, seq)
      },
      exit: (exit) => this.onExit(exit)
    }
  }

  private take(line: string, seq: number): void {
    if (seq <= this.seq) return
    this.seq = seq
    const message = parseLine(line)
    if (message && !this.exited && !this.dormant) this.driver.line(message, false)
  }

  /** Starts the agent, or reattaches to the one the pipe host still runs. */
  async begin(resume: string | undefined): Promise<GuiOpenResult> {
    // `pipeLink()` is asked at each use: after a pty host restart it routes to another host.
    const listed = (await this.deps.link().list().catch(() => [])).some((s) => s.id === this.id)
    // Also one that ended while no app was attached: its kept lines are the conversation, and only `attach` carries
    // its real stderr (the daemon hands such a session over once, then forgets it).
    if (listed) {
      this.early = []
      const snapshot = await this.deps.link().attach(this.id, this.handlers()).catch(() => null)
      if (snapshot) {
        this.driver = this.createDriver(this.agentSessionId, snapshot.answered)
        await this.reattach(snapshot)
        return { ok: true, state: this.snapshot(), ...(this.exited ? { exited: true } : {}) }
      }
      this.early = null
    }
    return this.spawn(resume)
  }

  private async spawn(resume: string | undefined): Promise<GuiOpenResult> {
    this.driver = this.createDriver(resume)
    // Claude and Codex do not replay a resumed conversation over the protocol: read it from the transcript. After an
    // edit the transcript still holds the cut turns until the new message is written: what was kept is drawn instead.
    if (this.kept) this.emit([{ type: 'reset', items: [...this.kept] }])
    else if (resume && this.protocol !== 'acp') {
      const items = await this.deps.history(this.launch.agent, this.launch.cwd, resume).catch(() => null)
      if (items && items.length > 0) this.emit([{ type: 'reset', items }])
    }
    let prepared: PreparedLaunch
    try {
      prepared = await this.deps.prepare(this.launch, this.owner!, resume)
    } catch (error) {
      this.exited = true
      this.settleReady()
      return { ok: false, reason: error instanceof Error ? error.message : String(error) }
    }
    this.binary = prepared.binary
    this.hookless = prepared.synthStatus === true
    if (this.stopped) return { ok: false, reason: pick(M).closed }
    const started = await this.deps
      .link()
      .spawn({ id: this.id, cwd: this.launch.cwd, agent: this.launch.agent, command: prepared.command, args: prepared.args, env: prepared.env, ...(prepared.baseEnv ? { baseEnv: prepared.baseEnv } : {}) }, this.handlers())
    if (!started.ok) {
      this.exited = true
      this.settleReady()
      this.reportEnded()
      return { ok: false, reason: pick(M).startFailed(prepared.binary, started.message) }
    }
    this.pid = started.pid
    this.driver.start()
    return { ok: true, state: this.snapshot() }
  }

  private async reattach(snapshot: PipeAttach & { hooks?: readonly unknown[] }): Promise<void> {
    if (this.owner && !snapshot.exit) this.deps.adopted(this.id, this.launch.agent, this.owner, Array.isArray(snapshot.hooks) ? snapshot.hooks : [])
    this.reattached = true
    this.muted = true
    this.replay = { items: [] }
    for (const line of snapshot.lines) {
      const message = parseLine(line)
      if (message) this.driver.line(message, true)
    }
    const replayed = this.replay.items
    this.replay = null
    // What the kept lines no longer hold (truncated, or a conversation resumed before) comes from the transcript.
    const id = this.agentSessionId ?? this.launch.resumeAgentSessionId
    const wantsHistory = (snapshot.truncated || this.launch.resumeAgentSessionId !== undefined) && this.protocol !== 'acp' && id !== undefined
    const history = wantsHistory ? await this.deps.history(this.launch.agent, this.launch.cwd, id).catch(() => null) : null
    const top = replayed.reduce((max, c) => Math.max(max, c.index), -1)
    if (history && history.length > top) {
      // The newest transcript items are the ones the kept lines describe: later changes to them land there.
      const offset = history.length - (top + 1)
      this.emit([{ type: 'reset', items: history }])
      for (let i = 0; i <= top; i++) this.indexes.set(i, offset + i)
    } else {
      this.emit([{ type: 'items', changes: replayed }])
    }
    this.seq = snapshot.seq
    const early = this.early ?? []
    this.early = null
    for (const { line, seq } of early) this.take(line, seq)
    this.muted = false
    this.resumeStatus()
    if (snapshot.exit) this.onExit(snapshot.exit)
    else this.driver.replayed()
  }

  /** After a replay: what the session is doing now, as one fresh set of status events. */
  private resumeStatus(): void {
    const tracker = createGuiStatusTracker()
    tracker.events([{ type: 'items', changes: this.state.items.map((item, index) => ({ index, item })) }])
    this.tracker = tracker
    // Claude's hooks carry no context under -p: it comes from here for every protocol.
    if (this.context !== undefined) this.status([{ type: 'context', context: this.context }])
    if (this.workflows) this.status([{ type: 'workflows', runs: this.workflows }])
    if (!this.synthStatus) return
    const out: AgentEvent[] = []
    if (this.state.busy) {
      const user = [...this.state.items].reverse().find((i) => i.kind === 'user')
      out.push(...tracker.sent(user?.kind === 'user' ? user.text : ''))
      for (const item of this.state.items) if (item.kind === 'tool' && item.state === 'running') out.push({ type: 'tool-start', tool: item.name, input: toolInputOf(item.name, item.arg) })
    }
    out.push(...tracker.events(this.state.prompts.map((prompt) => ({ type: 'prompt' as const, prompt }))))
    if (this.title) out.push({ type: 'agent-title', title: this.title })
    this.status(out)
  }

  /** The agent named the conversation: the session's title (PRD F2), as a hook-read title is for a TUI. */
  private named(raw: string): void {
    const title = cleanTitle(raw)
    if (!title || title === this.title) return
    this.title = title
    this.status([{ type: 'agent-title', title }])
  }

  private measured(context: ContextUsage | null): void {
    if (this.context !== undefined && (context === null ? this.context === null : this.context !== null && sameContext(this.context, context))) return
    this.context = context
    this.status([{ type: 'context', context }])
  }

  private started(): void {
    if (this.statusSessionId !== undefined && this.statusSessionId === this.agentSessionId) return
    this.statusSessionId = this.agentSessionId
    this.status(this.tracker.started(this.agentSessionId))
  }

  private becomeReady(): void {
    if (this.ready || this.exited) return
    this.ready = true
    this.settleReady()
    this.updateIdle()
    this.started()
    // The agent's last picks go first, so the first message already runs with them.
    if (this.reattached) this.sendInitial()
    else {
      this.picked = this.applyPicks().catch(() => {})
      void this.picked.finally(() => this.sendInitial())
    }
  }

  private sendInitial(): void {
    if (this.exited) return
    if (this.launch.initialPrompt && !this.initialSent && !this.reattached) {
      this.initialSent = true
      if (!this.state.busy && this.state.queued.length === 0) void this.sendNow(this.launch.initialPrompt, [])
      else this.enqueue(this.launch.initialPrompt, [])
    }
    this.pump()
  }

  /**
   * Figma 65: the effort and 快速 last used with this agent (the launch carries them). Applied once its pickers are in,
   * before the first message is sent; a value the current model does not offer is left alone.
   */
  private async applyPicks(): Promise<void> {
    const { effort, fast } = this.launch
    const effortOption = this.state.config.find((o) => o.category === 'thought_level')
    if (effort && effortOption && effortOption.current !== effort && effortOption.values.some((v) => v.value === effort)) {
      await this.setConfig(effortOption.id, effort)
    }
    const fastOption = this.state.config.find((o) => o.category === 'fast')
    const wanted = fast ? 'on' : 'off'
    if (fast !== undefined && fastOption && fastOption.current !== wanted) await this.setConfig(fastOption.id, wanted)
  }

  private status(events: AgentEvent[]): void {
    if (events.length === 0 || this.replay || this.muted) return
    this.deps.status(this.id, this.launch.agent, events, this.liveOwner())
  }

  private liveOwner(): O | null {
    return this.owner && !this.owner.isDestroyed() ? this.owner : null
  }

  /** Driver events: indexes mapped, folded into the state, queued for the owner, status derived. */
  emit(events: GuiEvent[]): void {
    const out: GuiEvent[] = []
    for (const event of events) {
      if (event.type === 'items' && this.replay) {
        this.replay.items.push(...event.changes)
        continue
      }
      if (event.type === 'items') {
        // One change at a time: a new index is the next free one only after the one before it landed.
        const changes = event.changes.map((c) => {
          const change = { index: this.indexOf(c.index), item: c.item }
          this.state = applyGuiEvent(this.state, { type: 'items', changes: [change] })
          return change
        })
        out.push({ type: 'items', changes })
        continue
      }
      // Later driver items follow a history put in with `reset`.
      if (event.type === 'reset') this.indexes.clear()
      // A turn's start, once, here: every view of the session counts from it (Figma 91).
      const stamped = event.type === 'busy' && event.busy && event.at === undefined && !this.state.busy ? { ...event, at: Date.now() } : event
      this.state = applyGuiEvent(this.state, stamped)
      out.push(stamped)
    }
    this.updateIdle()
    if (out.length === 0) return
    this.reportPrompts()
    if (this.synthStatus) this.status(this.tracker.events(out))
    this.queue(out)
    if (out.some((e) => e.type === 'busy' && !e.busy)) this.pump()
  }

  /** The open prompts, when they changed (`applyGuiEvent` keeps the array unless a prompt came, went, or a turn ended). */
  private reportPrompts(): void {
    if (!this.deps.prompts || this.state.prompts === this.reportedPrompts) return
    // A turn ending replaces the empty set with another empty one: telling the phone "nothing waits" again says nothing.
    if (this.state.prompts.length === 0 && this.reportedPrompts.length === 0) return
    this.reportedPrompts = this.state.prompts
    this.deps.prompts(this.id, this.state.prompts)
  }

  private indexOf(driverIndex: number): number {
    let index = this.indexes.get(driverIndex)
    if (index === undefined) {
      index = this.state.items.length
      this.indexes.set(driverIndex, index)
    }
    return index
  }

  private queue(events: GuiEvent[]): void {
    this.pending.push(...events)
    if (this.timer) return
    this.timer = setTimeout(() => this.flush(), this.deps.batchMs ?? 16)
  }

  flush(): void {
    if (this.timer) clearTimeout(this.timer)
    this.timer = null
    const events = newestLive(this.pending)
    this.pending = []
    const owner = this.liveOwner()
    if (events.length > 0 && owner) owner.send(GUI_IPC.events, { sessionId: this.id, events })
  }

  /** The state to draw now; what was waiting to be sent is in it. */
  snapshot(): GuiState {
    if (this.timer) clearTimeout(this.timer)
    this.timer = null
    this.pending = []
    return this.state
  }

  claim(owner: O): GuiState {
    this.owner = owner
    this.lastOwner = owner
    // A title that came while no window owned the session (reload, window closed) went nowhere: the new owner gets it.
    if (this.title) this.status([{ type: 'agent-title', title: this.title }])
    if (this.context !== undefined) this.status([{ type: 'context', context: this.context }])
    if (this.workflows) this.status([{ type: 'workflows', runs: this.workflows }])
    return this.snapshot()
  }

  release(owner: O): void {
    if (this.owner === owner) this.owner = null
  }

  /** Tells `deps.ended` once, however many ways the session has of ending. */
  private reportEnded(): void {
    if (this.endedReported) return
    this.endedReported = true
    this.deps.ended(this.id, this.launch.agent)
  }

  /** Resolves when the agent's handshake is done (true), or when the session ended before (false). */
  whenReady(): Promise<boolean> {
    if (this.ready) return Promise.resolve(!this.exited)
    if (this.exited) return Promise.resolve(false)
    return new Promise((resolve) => this.readyWaiters.push(resolve))
  }

  private settleReady(): void {
    const ok = this.ready && !this.exited
    for (const resolve of this.readyWaiters.splice(0)) resolve(ok)
  }

  /** Nothing for the agent to do now: no turn, nothing waiting on the user or queued, no background task. */
  private isIdle(): boolean {
    const { state } = this
    return this.ready && !this.exited && !this.stopped && !state.busy && state.prompts.length === 0 && state.queued.length === 0 && !this.driver?.backgroundWork?.()
  }

  /** Arms the release timer when the session became idle, clears it when it stopped being so; a running timer is kept. */
  private updateIdle(): void {
    if (!this.isIdle()) {
      if (this.idleTimer) clearTimeout(this.idleTimer)
      this.idleTimer = null
      return
    }
    if (this.idleTimer) return
    this.idleTimer = setTimeout(() => this.releaseIdle(), this.deps.idleReleaseMs ?? GUI_IDLE_RELEASE_MS)
    this.idleTimer.unref()
  }

  /** The user did something with the agent: the idle period starts over. */
  private restartIdle(): void {
    if (this.idleTimer) clearTimeout(this.idleTimer)
    this.idleTimer = null
    this.updateIdle()
  }

  /**
   * Kills the idle agent and keeps the session: the pipe's exit is ignored (`stopped`), nothing is reported as ended and
   * no failure is shown, the state stays. `GuiHost` wakes it before the next action.
   */
  private releaseIdle(): void {
    this.idleTimer = null
    if (!this.isIdle()) return
    this.dormant = true
    this.stopped = true
    this.flush()
    this.driver.closed()
    this.deps.released?.(this.id, this.launch.agent)
    this.deps.link().kill(this.id)
  }

  /**
   * Resolves once the released agent's process is gone (at most `capMs`): `claude -p` runs its SessionEnd hook after
   * SIGTERM and before it exits, so a wake that registers the session again earlier would see that hook end it. The pipe
   * link reports no exit for a killed session, so the pid is looked at.
   */
  async processGone(capMs = PROCESS_GONE_CAP_MS): Promise<void> {
    const pid = this.pid
    if (pid === undefined) return
    const end = Date.now() + capMs
    while (Date.now() < end) {
      try {
        process.kill(pid, 0)
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code === 'ESRCH') return
      }
      await new Promise((resolve) => setTimeout(resolve, 50))
    }
  }

  /** A wake could not start the agent: the same end a failed start has, with the failure shown above the composer. */
  abort(reason: string): void {
    this.stopped = true
    this.exited = true
    this.reportEnded()
    this.settleReady()
    this.emit([{ type: 'live', live: null }, { type: 'busy', busy: false }, { type: 'failure', failure: reason }])
    this.flush()
  }

  private async sendNow(text: string, attachments: readonly string[]): Promise<boolean> {
    this.emit([{ type: 'busy', busy: true }])
    if (this.synthStatus) this.status(this.tracker.sent(text))
    const ok = await this.driver.send(text, attachments).catch(() => false)
    if (!ok && !this.exited) this.emit([{ type: 'busy', busy: false }])
    return ok
  }

  private enqueue(text: string, attachments: readonly string[]): void {
    const id = `q${++this.queuedSeq}`
    if (attachments.length > 0) this.attachments.set(id, [...attachments])
    this.emit([{ type: 'queued', queued: [...this.state.queued, { id, text }] }])
  }

  /** The next queued message, once the turn is over. */
  private pump(): void {
    if (!this.ready || this.exited || this.state.busy || this.state.queued.length === 0) return
    const [next, ...rest] = this.state.queued
    const attachments = this.attachments.get(next!.id) ?? []
    this.attachments.delete(next!.id)
    this.emit([{ type: 'queued', queued: rest }])
    void this.sendNow(next!.text, attachments)
  }

  async send(text: string, attachments: readonly string[]): Promise<GuiSendResult> {
    if (this.exited) return { ok: false, reason: this.state.failure ?? pick(M).exited }
    // Still starting (a new chat, or one woken after its idle release) with nothing ahead of it: the message is the next
    // turn, not one queued behind a turn (排队), so it waits for the agent and goes out as soon as it is up.
    if (!this.ready && !this.state.busy && this.state.queued.length === 0) {
      const up = await this.whenReady()
      await this.picked
      if (!up || this.exited) return { ok: false, reason: this.state.failure ?? pick(M).exited }
    }
    if (!this.ready || this.state.busy || this.state.queued.length > 0) {
      this.enqueue(text, attachments)
      return { ok: true, queued: true }
    }
    return (await this.sendNow(text, attachments)) ? { ok: true, queued: false } : { ok: false, reason: pick(M).sendFailed }
  }

  editQueued(queuedId: string, text: string): boolean {
    if (!this.state.queued.some((q) => q.id === queuedId)) return false
    if (!text.trim()) {
      this.attachments.delete(queuedId)
      this.emit([{ type: 'queued', queued: this.state.queued.filter((q) => q.id !== queuedId) }])
    } else this.emit([{ type: 'queued', queued: this.state.queued.map((q) => (q.id === queuedId ? { ...q, text } : q)) }])
    return true
  }

  answer(answer: GuiAnswer): boolean {
    return !this.exited && this.driver.answer(answer)
  }

  interrupt(): boolean {
    return !this.exited && this.driver.interrupt()
  }

  async stopTask(taskId: string): Promise<boolean> {
    return !this.exited && ((await this.driver.stopTask?.(taskId)) ?? false)
  }

  rewindFiles(messageId: string, dryRun: boolean): Promise<{ ok: true; files: number } | { ok: false; reason: string }> {
    if (this.exited || !this.driver.rewindFiles) return Promise.resolve({ ok: false, reason: pick(M).cantRewind })
    return this.driver.rewindFiles(messageId, dryRun).catch((error: unknown) => ({ ok: false as const, reason: String(error) }))
  }

  async setConfig(optionId: string, value: string): Promise<boolean> {
    if (this.exited) return false
    const ok = await this.driver.setConfig(optionId, value).catch(() => false)
    this.restartIdle()
    return ok
  }

  private fail(reason: string): void {
    if (this.exited) return
    this.stopped = true
    this.deps.link().kill(this.id)
    this.end(reason)
  }

  private onExit(exit: PipeExit): void {
    if (this.stopped || this.exited) return
    this.end(exitReason(exit, this.binary))
  }

  private end(reason: string): void {
    this.exited = true
    this.settleReady()
    this.driver?.closed()
    this.emit([{ type: 'live', live: null }, { type: 'busy', busy: false }, { type: 'failure', failure: reason }])
    this.status(this.tracker.exit())
    this.flush()
    this.reportEnded()
  }

  /** `replaced`: another session takes this one's place at once (a wake), so it is not reported as ended. */
  stop(replaced = false): void {
    if (this.stopped && !this.dormant) return
    // A released agent's process and driver are gone already.
    const released = this.dormant
    this.dormant = false
    this.stopped = true
    if (this.idleTimer) clearTimeout(this.idleTimer)
    this.idleTimer = null
    if (this.timer) clearTimeout(this.timer)
    this.timer = null
    if (!released) {
      this.driver?.closed()
      this.deps.link().kill(this.id)
    }
    if (!this.exited) {
      this.exited = true
      this.settleReady()
      // Nothing waits on a session that is gone (a stop sends no events of its own).
      if (this.deps.prompts && this.state.prompts.length > 0) {
        this.state = { ...this.state, prompts: [] }
        this.reportPrompts()
      }
      if (!replaced) this.reportEnded()
    }
  }
}

/**
 * A batch with only its last `live` event: each one is the whole streamed text so far and nothing else reads it, so the
 * folded state is the same, and a long answer no longer crosses IPC once per delta.
 */
function newestLive(events: GuiEvent[]): GuiEvent[] {
  let last = -1
  for (let i = events.length - 1; i >= 0 && last < 0; i--) if (events[i]!.type === 'live') last = i
  return last < 0 ? events : events.filter((event, i) => event.type !== 'live' || i === last)
}

function parseLine(line: string): Record<string, unknown> | null {
  // A login shell's rc files may print to stdout before the agent starts.
  if (!line.startsWith('{')) return null
  try {
    const value: unknown = JSON.parse(line)
    return isRec(value) ? value : null
  } catch {
    return null
  }
}

/** The model, effort and 快速 chosen in the session now (they may differ from the launch's): a restart keeps them. */
function currentModel(state: GuiState): Pick<GuiLaunch, 'model' | 'effort' | 'fast'> {
  const now = (category: GuiConfigOption['category']) => state.config.find((o) => o.category === category)?.current
  const model = now('model')
  const effort = now('thought_level')
  const fast = now('fast')
  return { ...(model ? { model } : {}), ...(effort ? { effort } : {}), ...(fast ? { fast: fast === 'on' } : {}) }
}

type Awake<O extends GuiOwner> = { ok: true; session: GuiSession<O> } | { ok: false; reason: string }

export class GuiHost<O extends GuiOwner> {
  private readonly sessions = new Map<string, GuiSession<O>>()
  /** Wakes in progress, so two actions on one released session start one agent. */
  private readonly waking = new Map<string, Promise<Awake<O>>>()

  constructor(private readonly deps: GuiHostDeps<O>) {}

  /** Starts the agent if it is not running (or reattaches to it); the caller becomes the session's owner. */
  async open(launch: GuiLaunch, owner: O): Promise<GuiOpenResult> {
    const existing = this.sessions.get(launch.sessionId)
    if (existing && !existing.exited) return { ok: true, state: existing.claim(owner) }
    // Ended (exit, failure): a new process continues the same conversation.
    const resume = existing?.agentSessionId ?? launch.resumeAgentSessionId
    if (existing) existing.stop()
    const session = new GuiSession({ ...launch, ...(resume ? { resumeAgentSessionId: resume } : {}) }, owner, this.deps, this.relaunchOf(launch.sessionId))
    this.sessions.set(launch.sessionId, session)
    const result = await session.begin(resume)
    if (!result.ok && this.sessions.get(launch.sessionId) === session) this.sessions.delete(launch.sessionId)
    return result
  }

  has(sessionId: string): boolean {
    return this.sessions.has(sessionId)
  }

  /** The window a GUI session belongs to (dispatch, remote and IPC ownership checks). */
  ownerOf(sessionId: string): O | null {
    const owner = this.sessions.get(sessionId)?.owner
    return owner && !owner.isDestroyed() ? owner : null
  }

  async send(sessionId: string, message: { text: string; attachments: readonly string[] }): Promise<GuiSendResult> {
    const awake = await this.awake(sessionId)
    if (!awake) return { ok: false, reason: pick(M).noSession }
    return awake.ok ? awake.session.send(message.text, message.attachments) : { ok: false, reason: awake.reason }
  }

  answer(sessionId: string, answer: GuiAnswer): boolean {
    return this.sessions.get(sessionId)?.answer(answer) ?? false
  }

  interrupt(sessionId: string): boolean {
    return this.sessions.get(sessionId)?.interrupt() ?? false
  }

  stopTask(sessionId: string, taskId: string): Promise<boolean> {
    return this.sessions.get(sessionId)?.stopTask(taskId) ?? Promise.resolve(false)
  }

  async setConfig(sessionId: string, optionId: string, value: string): Promise<boolean> {
    const wasDormant = this.sessions.get(sessionId)?.dormant === true
    const awake = await this.awake(sessionId)
    if (awake?.ok !== true) return false
    // A woken agent takes pickers once its handshake is done.
    if (wasDormant && !(await awake.session.whenReady())) return false
    return awake.session.setConfig(optionId, value)
  }

  editQueued(sessionId: string, queuedId: string, text: string): boolean {
    return this.sessions.get(sessionId)?.editQueued(queuedId, text) ?? false
  }

  /**
   * Asks again from the earlier prompt `messageId` (PRD F23 编辑, Figma 54C): the agent is restarted on the
   * conversation before it (Claude `--resume-session-at`; a new conversation for the first message) and `text` goes as
   * its first message. Files the agent changed stay as they are.
   */
  edit(sessionId: string, messageId: string, text: string): Promise<GuiOpenResult> {
    return this.restartBefore(sessionId, messageId, text)
  }

  /**
   * Figma 90G: what 回退 to before the prompt `messageId` can do — the conversation (an agent that can edit) and how
   * many files the code would get back (a dry run of the agent's file checkpoint).
   */
  async rewindInfo(sessionId: string, messageId: string): Promise<GuiRewindInfo> {
    const session = this.sessions.get(sessionId)
    if (!session || session.exited) return { conversation: false, files: null }
    const known = session.state.items.some((item) => item.kind === 'user' && item.id === messageId)
    const conversation = known && guiCanEdit(session.launch.agent)
    // A released agent is not woken to count files: `rewind` wakes it when it needs them.
    if (!known || session.dormant || !guiCanRewindFiles(session.launch.agent)) return { conversation, files: null }
    const dry = await session.rewindFiles(messageId, true)
    return { conversation, files: dry.ok ? dry.files : null }
  }

  /**
   * Figma 90G: back to before the prompt `messageId`. The code first (the agent puts back the files it changed since),
   * then the conversation, restarted as an edit is but with nothing sent; the renderer puts the prompt back in the
   * composer. Not while a turn runs or something waits on the user.
   */
  async rewind(sessionId: string, messageId: string, scope: GuiRewindScope): Promise<GuiOpenResult> {
    // Putting the files back is the agent's work; the conversation alone restarts the agent anyway.
    if (scope !== 'conversation' && this.sessions.get(sessionId)?.dormant) {
      const woken = await this.awake(sessionId)
      if (woken && !woken.ok) return { ok: false, reason: woken.reason }
      if (woken) await woken.session.whenReady()
    }
    const session = this.sessions.get(sessionId)
    if (!session || session.exited) return { ok: false, reason: pick(M).cantRewind }
    const { state } = session
    if (state.busy || state.prompts.length > 0 || state.queued.length > 0) return { ok: false, reason: pick(M).stopFirst }
    // Both: the conversation side is checked first, so files are never put back for a conversation that cannot follow.
    if (scope === 'both') {
      const blocked = await this.restartBlocked(sessionId, messageId)
      if (blocked) return { ok: false, reason: blocked }
    }
    if (scope !== 'conversation') {
      const done = await session.rewindFiles(messageId, false)
      if (!done.ok) return { ok: false, reason: done.reason }
    }
    if (scope === 'code') return { ok: true, state: session.state }
    const restarted = await this.restartBefore(sessionId, messageId)
    // The code went back already: say so with why the conversation did not.
    return restarted.ok || scope === 'conversation' ? restarted : { ok: false, reason: pick(M).codeRewound(restarted.reason) }
  }

  /** Why the conversation cannot restart before `messageId` now (restartBefore's checks); null when it can. */
  private async restartBlocked(sessionId: string, messageId: string): Promise<string | null> {
    const session = this.sessions.get(sessionId)
    if (!session || session.exited || !guiCanEdit(session.launch.agent)) return pick(M).cantEdit
    const { state, launch } = session
    if (state.busy || state.prompts.length > 0 || state.queued.length > 0) return pick(M).stopFirst
    if (!session.owner || !state.items.some((item) => item.kind === 'user' && item.id === messageId)) return pick(M).noMessage
    const agentSessionId = session.agentSessionId
    const at = agentSessionId ? await this.deps.resumePoint(launch.agent, launch.cwd, agentSessionId, messageId).catch(() => undefined) : null
    return at === undefined ? pick(M).notInTranscript : null
  }

  /** Figma 90G′: the conversation's edited messages with their earlier versions; [] while there is no transcript yet. */
  async branches(sessionId: string): Promise<GuiBranch[]> {
    const session = this.sessions.get(sessionId)
    if (!session || !session.agentSessionId || !this.deps.branches || !guiCanEdit(session.launch.agent)) return []
    const { launch, agentSessionId } = session
    const found = await this.deps.branches(launch.agent, launch.cwd, agentSessionId).catch(() => [])
    // Only messages the chat still has (the transcript may be ahead of or behind what is drawn).
    const ids = new Set(session.state.items.flatMap((item) => (item.kind === 'user' ? [item.id] : [])))
    return found.filter((b) => ids.has(b.messageId))
  }

  /** Restarts the agent on the conversation before the prompt `messageId`, sending `text` first when there is one. */
  private async restartBefore(sessionId: string, messageId: string, text?: string): Promise<GuiOpenResult> {
    const session = this.sessions.get(sessionId)
    if (!session || session.exited || !guiCanEdit(session.launch.agent)) return { ok: false, reason: pick(M).cantEdit }
    const { state, launch } = session
    if (state.busy || state.prompts.length > 0 || state.queued.length > 0) return { ok: false, reason: pick(M).stopFirst }
    const index = state.items.findIndex((item) => item.kind === 'user' && item.id === messageId)
    const owner = session.owner
    if (index < 0 || !owner) return { ok: false, reason: pick(M).noMessage }
    const agentSessionId = session.agentSessionId
    const at = agentSessionId ? await this.deps.resumePoint(launch.agent, launch.cwd, agentSessionId, messageId).catch(() => undefined) : null
    if (at === undefined) return { ok: false, reason: pick(M).notInTranscript }
    if (this.sessions.get(sessionId) !== session || session.state.busy) return { ok: false, reason: pick(M).stopFirst }
    const next: GuiLaunch = { ...launch, ...currentModel(state) }
    delete next.initialPrompt
    if (text !== undefined) next.initialPrompt = text
    delete next.resumeAgentSessionId
    delete next.resumeAt
    if (at && agentSessionId) Object.assign(next, { resumeAgentSessionId: agentSessionId, resumeAt: at })
    // The pipe host drops a killed session at once (messages are handled in order): `begin` starts a new process.
    this.sessions.delete(sessionId)
    session.stop()
    // The shorter conversation's context is not known until its next reply.
    this.deps.status(sessionId, launch.agent, [{ type: 'context', context: null }], owner)
    const replacement = new GuiSession(next, owner, this.deps, this.relaunchOf(sessionId), state.items.slice(0, index))
    this.sessions.set(sessionId, replacement)
    const result = await replacement.begin(next.resumeAgentSessionId)
    if (!result.ok && this.sessions.get(sessionId) === replacement) this.sessions.delete(sessionId)
    return result
  }

  private relaunchOf(sessionId: string) {
    return (change: { permission: GuiPermission; plan: boolean }) => this.relaunch(sessionId, change)
  }

  /**
   * Restarts the agent on its conversation with another launch-argument permission or 计划 (Figma 56, Grok), or another
   * model or thinking level (Pi): not while a turn runs or something waits. An ACP agent replays the conversation
   * (`session/load`); Pi does not, so what is drawn stays.
   */
  private async relaunch(sessionId: string, change: { permission: GuiPermission; plan: boolean }): Promise<boolean> {
    const session = this.sessions.get(sessionId)
    const owner = session?.owner
    const agentSessionId = session?.agentSessionId
    if (!session || session.exited || !owner || !agentSessionId) return false
    const { state, launch } = session
    if (state.busy || state.prompts.length > 0 || state.queued.length > 0) return false
    const kept = AGENT_GUI[launch.agent]?.protocol === 'pi-rpc' || !session.replays ? state.items.slice() : []
    const { result } = await this.resume(session, owner, { ...launch, permission: change.permission, plan: change.plan }, kept)
    if (!result.ok && !owner.isDestroyed()) {
      // The chat was cleared for the replay (or kept, Pi): say why nothing more comes.
      owner.send(GUI_IPC.events, { sessionId, events: [{ type: 'failure', failure: result.reason }] })
    }
    return result.ok
  }

  /**
   * Replaces `session` with a new one that starts its agent on the same conversation (the model, effort and 快速 now
   * chosen; `launch` otherwise): a failed start drops the replacement from the host.
   */
  private async resume(session: GuiSession<O>, owner: O, launch: GuiLaunch, kept: ChatItem[], quiet = false): Promise<{ result: GuiOpenResult; replacement: GuiSession<O>; current: boolean }> {
    const { id: sessionId, state, agentSessionId } = session
    const next: GuiLaunch = { ...launch, ...currentModel(state), ...(agentSessionId ? { resumeAgentSessionId: agentSessionId } : {}) }
    delete next.initialPrompt
    delete next.resumeAt
    this.sessions.delete(sessionId)
    session.stop(quiet)
    const replacement = new GuiSession(next, owner, this.deps, this.relaunchOf(sessionId), kept)
    this.sessions.set(sessionId, replacement)
    const result = await replacement.begin(agentSessionId)
    // False when the user closed the session while it started (`stop` took it out of the host already).
    const current = this.sessions.get(sessionId) === replacement
    if (!result.ok && current) this.sessions.delete(sessionId)
    return { result, replacement, current }
  }

  /**
   * The session ready for an action that needs its agent: a released one (PRD F23) is first restarted on its conversation
   * with the permission and 计划 it had, also when no window owns it (a phone's message, `wavi send`). A failed wake is
   * a failed start: the failure is in the chat and the session has ended. Null: no such session.
   */
  private async awake(sessionId: string): Promise<Awake<O> | null> {
    const session = this.sessions.get(sessionId)
    if (!session) return null
    if (!session.dormant) return { ok: true, session }
    const running = this.waking.get(sessionId)
    if (running) return running
    const wake = this.wake(session).finally(() => this.waking.delete(sessionId))
    this.waking.set(sessionId, wake)
    return wake
  }

  private async wake(session: GuiSession<O>): Promise<Awake<O>> {
    await session.processGone()
    // Closed while waiting for the old process: nothing to start.
    if (this.sessions.get(session.id) !== session) return { ok: false, reason: pick(M).closed }
    // The conversation the chat holds goes on drawn; an ACP agent replays it over its protocol instead.
    const kept = AGENT_GUI[session.launch.agent]?.protocol === 'acp' && session.replays ? [] : session.state.items.slice()
    // The permission and 计划 the pickers show now, not the ones it was launched with.
    const { permission, plan } = picksOf(session.state.config)
    const launch: GuiLaunch = { ...session.launch, ...(permission ? { permission } : {}), ...(plan !== undefined ? { plan } : {}) }
    const { result, replacement, current } = await this.resume(session, session.owner ?? session.lastOwner, launch, kept, true)
    if (result.ok) return { ok: true, session: replacement }
    if (!current) return { ok: false, reason: result.reason }
    // The replacement stays, ended, so the chat shows why and a later `open` starts a new process.
    this.sessions.set(session.id, replacement)
    replacement.abort(result.reason)
    return { ok: false, reason: result.reason }
  }

  stop(sessionId: string): void {
    const session = this.sessions.get(sessionId)
    if (!session) return
    this.sessions.delete(sessionId)
    session.stop()
  }

  /**
   * Ends a session's process, also one this host never opened (an earlier app run started it and the pty daemon kept
   * it): that one is killed in the pipe host once the host lists it as a pipe session (a `kill` of a terminal's id would
   * end the terminal).
   */
  async end(sessionId: string): Promise<void> {
    if (this.sessions.has(sessionId)) return this.stop(sessionId)
    const listed = await this.deps
      .link()
      .list()
      .catch(() => [])
    if (listed.some((s) => s.id === sessionId) && !this.sessions.has(sessionId)) this.deps.link().kill(sessionId)
  }

  /** A window is gone: its sessions keep running for the next `open` (a reload, or the next app run with the daemon). */
  release(owner: O): void {
    for (const session of this.sessions.values()) session.release(owner)
  }

  /** Every session's id (to end the in-process ones when the app quits). */
  ids(): string[] {
    return [...this.sessions.keys()]
  }

  state(sessionId: string): GuiState | null {
    return this.sessions.get(sessionId)?.state ?? null
  }
}
