// A GUI session's chat view (PRD F23, Figma 49″C–F), the decisions behind it kept apart from React so they can be
// tested: how the feed groups items, what a tool row says, what each card's buttons and keys do, the composer's keys
// and the pickers under it. Pure.
import { CLI_AGENTS, type CliAgent } from '@shared/agents'
import { isWaviRun, looksLikeReport, parseNoticeText, parseReportText, waviRunIds, type ParsedReport } from '@shared/dispatch'
import { AGENT_GUI, binaryInstalled, guiAvailability } from '@shared/gui-agents'
import type { GuiCommand, GuiConfigOption, GuiPermission, GuiPermissionOption, GuiPrompt, GuiQuestion, GuiState } from '@shared/gui-chat'
import { defineMessages, pick } from '@shared/i18n'
import { composerPickers, isGuiPermission } from '@shared/gui-chat'
import type { ChatItem, ChatTodo, FileDiff } from '@shared/transcript-chat'
import type { SessionId, SessionStatus } from '@shared/types'
import type { AgentAvailability, FileKind } from '@shared/ipc'
import { listedAgents } from '../new-session/model'
import { CUT_ESCAPE, ESCAPES } from './ansi'

type GroupKind = 'run' | 'read' | 'edit' | 'search' | 'fetch' | 'todo' | 'output' | 'stop' | 'write' | 'delete' | 'move' | 'web-search' | 'skill' | 'think' | 'mode' | 'tool'

/** A template with its `{name}` places filled, in one pass (what is put in is never read as a place). */
const fill = (template: string, values: Readonly<Record<string, string | number>>): string =>
  template.replace(/\{(\w+)\}/g, (place: string, name: string) => (Object.hasOwn(values, name) ? String(values[name]) : place))

// The tool words are templates, not functions: the iPhone app gets the same ones (`phoneToolWords`).
const M = defineMessages({
  zh: {
    thought: '思考了',
    thoughtFor: '思考了 {time}',
    /** 「N 个失败」 at a summary row's end. */
    failed: '{n} 个失败',
    /** Figma 59J: a tool row's verb, by the tool's name. */
    verbs: {
      Read: '读取',
      Edit: '编辑',
      MultiEdit: '编辑',
      Write: '写入',
      NotebookEdit: '编辑',
      Bash: '运行',
      BashOutput: '读取输出',
      KillShell: '停止',
      Grep: '搜索',
      Glob: '查找文件',
      WebFetch: '读取',
      WebSearch: '搜索网页',
      Agent: '子 agent',
      Task: '子 agent',
      Subagent: '子 agent',
      TodoWrite: '任务',
      Plan: '任务',
      Skill: 'Skill',
      ExitPlanMode: '计划',
      Delete: '删除',
      Move: '移动',
      Search: '搜索',
      Think: '思考',
      Fetch: '读取',
      Mode: '切换模式',
      ViewImage: '查看图片',
      ImageGeneration: '生成图片',
      Tool: '工具'
    },
    group: {
      run: '运行了 {n} 条命令',
      read: '读取了 {n} 个文件',
      edit: '编辑了 {n} 个文件',
      search: '搜索了 {n} 次',
      fetch: '读取了 {n} 个网页',
      todo: '更新了任务',
      output: '读取了 {n} 次输出',
      stop: '停止了 {n} 条命令',
      write: '写入了 {n} 个文件',
      delete: '删除了 {n} 个文件',
      move: '移动了 {n} 个文件',
      'web-search': '搜索了 {n} 次网页',
      skill: '用了 {n} 个 Skill',
      think: '思考了 {n} 次',
      mode: '切换了模式',
      tool: '用了 {n} 次工具'
    } satisfies Record<GroupKind, string>,
    /** What `group` says of one, where the language says it another way (Chinese does not). */
    groupOne: {} as Partial<Record<GroupKind, string>>,
    skillOne: '用了 Skill {arg}',
    otherTool: '用了 {name} {n} 次',
    otherToolOne: '用了 {name} {n} 次',
    groupSeparator: '，',
    wantsRun: (agent: string) => `${agent} 要运行一条命令`,
    wantsEdit: (agent: string) => `${agent} 要修改文件`,
    wantsRead: (agent: string) => `${agent} 要读取文件`,
    wantsNetwork: (agent: string) => `${agent} 要访问网络`,
    wantsTool: (agent: string, tool: string) => `${agent} 要使用 ${tool}`,
    wantsConfirm: (agent: string) => `${agent} 要你确认`,
    plan: '计划',
    commands: '命令',
    model: '模型',
    effort: '推理强度',
    permissions: '权限',
    mode: '模式'
  },
  en: {
    thought: 'Thought',
    thoughtFor: 'Thought for {time}',
    failed: '{n} failed',
    verbs: {
      Read: 'Read',
      Edit: 'Edit',
      MultiEdit: 'Edit',
      Write: 'Write',
      NotebookEdit: 'Edit',
      Bash: 'Run',
      BashOutput: 'Read output',
      KillShell: 'Stop',
      Grep: 'Search',
      Glob: 'Find files',
      WebFetch: 'Fetch',
      WebSearch: 'Search web',
      Agent: 'Subagent',
      Task: 'Subagent',
      Subagent: 'Subagent',
      TodoWrite: 'Tasks',
      Plan: 'Tasks',
      Skill: 'Skill',
      ExitPlanMode: 'Plan',
      Delete: 'Delete',
      Move: 'Move',
      Search: 'Search',
      Think: 'Think',
      Fetch: 'Fetch',
      Mode: 'Switch mode',
      ViewImage: 'View image',
      ImageGeneration: 'Generate image',
      Tool: 'Tool'
    },
    group: {
      run: 'Ran {n} commands',
      read: 'Read {n} files',
      edit: 'Edited {n} files',
      search: 'Searched {n} times',
      fetch: 'Read {n} web pages',
      todo: 'Updated tasks',
      output: 'Read output {n} times',
      stop: 'Stopped {n} commands',
      write: 'Wrote {n} files',
      delete: 'Deleted {n} files',
      move: 'Moved {n} files',
      'web-search': 'Searched the web {n} times',
      skill: 'Used {n} Skills',
      think: 'Thought {n} times',
      mode: 'Switched mode',
      tool: 'Used tools {n} times'
    },
    groupOne: {
      run: 'Ran {n} command',
      read: 'Read {n} file',
      edit: 'Edited {n} file',
      search: 'Searched once',
      fetch: 'Read {n} web page',
      output: 'Read output once',
      stop: 'Stopped {n} command',
      write: 'Wrote {n} file',
      delete: 'Deleted {n} file',
      move: 'Moved {n} file',
      'web-search': 'Searched the web once',
      skill: 'Used {n} Skill',
      think: 'Thought once',
      tool: 'Used tools once'
    } as Partial<Record<GroupKind, string>>,
    skillOne: 'Used Skill {arg}',
    otherTool: 'Used {name} {n} times',
    otherToolOne: 'Used {name} once',
    groupSeparator: ', ',
    wantsRun: (agent: string) => `${agent} wants to run a command`,
    wantsEdit: (agent: string) => `${agent} wants to edit files`,
    wantsRead: (agent: string) => `${agent} wants to read files`,
    wantsNetwork: (agent: string) => `${agent} wants to access the network`,
    wantsTool: (agent: string, tool: string) => `${agent} wants to use ${tool}`,
    wantsConfirm: (agent: string) => `${agent} needs your confirmation`,
    plan: 'Plan',
    commands: 'Commands',
    model: 'Model',
    effort: 'Effort',
    permissions: 'Permissions',
    mode: 'Mode'
  }
})

// --- the feed (Figma 49″C) ----------------------------------------------------------------------------------------

export type StepItem = Extract<ChatItem, { kind: 'tool' | 'thinking' }>

/** What a subagent did, under its Agent row (Figma 59J): its calls, its thinking and its words. */
export type NestedItem = Extract<ChatItem, { kind: 'tool' | 'thinking' | 'text' }>

/**
 * One block of the feed: a run of tool and thinking rows (8 apart inside, Figma `Steps`), or any other single item.
 * Blocks are 16 apart. `key` stays the same while a block grows, so React keeps its rows. `nested`: what each subagent
 * row of the run (Agent / Task, by id) has under it, its own subagents' too.
 */
export type FeedBlock =
  | { kind: 'steps'; key: string; items: StepItem[]; nested: ReadonlyMap<string, readonly NestedItem[]> }
  | { kind: 'item'; key: string; item: Exclude<ChatItem, StepItem> }

const isStep = (item: ChatItem): item is StepItem => item.kind === 'tool' || item.kind === 'thinking'

/** Tools that run a subagent: Claude's Agent / Task, a Codex collab call (codex-app-server.ts). */
export const isSubagentTool = (name: string): boolean => name === 'Agent' || name === 'Task' || name === 'Subagent'
/** Claude's Workflow call (PRD F25): drawn as its run's card. */
export const isWorkflowTool = (name: string): boolean => name === 'Workflow'

/**
 * The feed's blocks. A subagent's items (`parent`) go under their Agent row wherever that row is in the list (it may
 * come after them); without it in the list they show at the top level.
 */
export function feedBlocks(items: readonly ChatItem[]): FeedBlock[] {
  const tools = new Set<string>()
  for (const item of items) if (item.kind === 'tool') tools.add(item.id)
  const children = new Map<string, NestedItem[]>()
  const top: ChatItem[] = []
  for (const item of items) {
    const parent = 'parent' in item ? item.parent : undefined
    if (parent !== undefined && parent !== item.id && tools.has(parent) && item.kind !== 'user' && item.kind !== 'system' && item.kind !== 'unknown') {
      const list = children.get(parent)
      if (list) list.push(item)
      else children.set(parent, [item])
    } else top.push(item)
  }
  const blocks: FeedBlock[] = []
  let run: { items: StepItem[]; nested: Map<string, readonly NestedItem[]> } | null = null
  for (const item of top) {
    if (item.kind === 'unknown') continue
    if (!isStep(item)) {
      run = null
      blocks.push({ kind: 'item', key: item.id, item })
      continue
    }
    if (run) run.items.push(item)
    else {
      run = { items: [item], nested: new Map() }
      blocks.push({ kind: 'steps', key: item.id, ...run })
    }
    // This row's subtree: its children, theirs, … (each id once).
    const stack = [item.id]
    while (stack.length > 0) {
      const id = stack.pop()!
      const list = children.get(id)
      if (!list || run.nested.has(id)) continue
      run.nested.set(id, list)
      for (const child of list) if (child.kind === 'tool') stack.push(child.id)
    }
  }
  return blocks
}

// --- dispatch in the feed (Figma 68′) -------------------------------------------------------------------------------

/** A `wavi run` row: the graph of the turn's dispatch (the sessions its calls named), or a call drawn by that graph. */
export type DispatchRow = { kind: 'graph'; ids: SessionId[] } | { kind: 'merged' }

/**
 * The turn's `wavi run` calls (a shell call of the agent itself, not a subagent's) that named a session: the first is
 * drawn as the graph of them all, the rest leave the feed. A call still running, or refused, stays a tool row.
 */
export function dispatchRows(items: readonly ChatItem[]): ReadonlyMap<string, DispatchRow> {
  const rows = new Map<string, DispatchRow>()
  let head: { kind: 'graph'; ids: SessionId[] } | null = null
  for (const item of items) {
    if (item.kind === 'user') head = null
    if (item.kind !== 'tool' || item.parent !== undefined || item.name !== 'Bash' || item.state === 'running' || !item.output) continue
    if (!isWaviRun(item.input ?? item.arg)) continue
    const ids = waviRunIds(plainOutput(item.output))
    if (ids.length === 0) continue
    if (head) {
      head.ids.push(...ids)
      rows.set(item.id, { kind: 'merged' })
    } else {
      head = { kind: 'graph', ids: [...ids] }
      rows.set(item.id, head)
    }
  }
  return rows
}

/** What a steps block draws of dispatch, as a string: the block re-renders when it changes (`''`: nothing). */
export function dispatchKey(block: FeedBlock, rows: ReadonlyMap<string, DispatchRow>): string {
  if (block.kind !== 'steps' || rows.size === 0) return ''
  return block.items
    .flatMap((item) => {
      const row = rows.get(item.id)
      return row ? [`${item.id}=${row.kind === 'graph' ? row.ids.join(',') : ''}`] : []
    })
    .join(';')
}

/** Wavi's own message in the chat: a report drawn as cards, a notice as a line — never the user's bubble. */
export type WaviMessage = { kind: 'report'; reports: ParsedReport[] } | { kind: 'notice'; notice: NonNullable<ReturnType<typeof parseNoticeText>> }

export function waviMessage(text: string): WaviMessage | null {
  const reports = parseReportText(text)
  if (reports && reports.length > 0) return { kind: 'report', reports }
  const notice = parseNoticeText(text)
  return notice ? { kind: 'notice', notice } : null
}

/** The children whose report reached this chat. */
export function reportedChildren(items: readonly ChatItem[]): ReadonlySet<SessionId> {
  const out = new Set<SessionId>()
  for (const item of items) if (item.kind === 'user') for (const r of parseReportText(item.text) ?? []) out.add(r.childId)
  return out
}

/** Requests that never became sessions — turned down, or not answered in time — by Wavi's notices in the chat. */
export function dispatchOutcomes(items: readonly ChatItem[]): ReadonlyMap<SessionId, { outcome: 'declined' | 'timeout'; title: string }> {
  const out = new Map<SessionId, { outcome: 'declined' | 'timeout'; title: string }>()
  for (const item of items) {
    if (item.kind !== 'user') continue
    const notice = parseNoticeText(item.text)
    if (!notice || notice.outcome === 'started') continue
    notice.ids.forEach((id, i) => out.set(id, { outcome: notice.outcome as 'declined' | 'timeout', title: notice.titles[i] ?? '' }))
  }
  return out
}

/** When the user last wrote here themselves (Wavi's messages are not theirs); null before that. */
export function lastUserAt(items: readonly ChatItem[]): number | null {
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i]
    if (item?.kind === 'user' && !looksLikeReport(item.text)) return item.at
  }
  return null
}

/** Whether a block holds the row `id`, at the top of its run or under a subagent row. */
export function blockHas(block: FeedBlock, id: string): boolean {
  if (block.kind === 'item') return block.item.id === id
  return block.items.some((i) => i.id === id) || [...block.nested.values()].some((list) => list.some((i) => i.id === id))
}

/** 0:42, 2:05, 1:02:05 — how long a subagent ran (Figma 59J). */
export function elapsedLabel(ms: number): string {
  const total = Math.max(0, Math.floor(ms / 1000))
  const s = String(total % 60).padStart(2, '0')
  const m = Math.floor(total / 60)
  return m < 60 ? `${m}:${s}` : `${Math.floor(m / 60)}:${String(m % 60).padStart(2, '0')}:${s}`
}

/** A subagent row's time: since it started while it runs, its own duration once done; null when unknown. */
export function subagentElapsed(item: Extract<ChatItem, { kind: 'tool' }>, now: number): string | null {
  if (item.state === 'running') return item.at > 0 ? elapsedLabel(now - item.at) : null
  return item.ms !== undefined ? elapsedLabel(item.ms) : null
}

const lastUserKey = (blocks: readonly FeedBlock[]): string | null => {
  for (let i = blocks.length - 1; i >= 0; i--) {
    const block = blocks[i]!
    if (block.kind === 'item' && block.item.kind === 'user') return block.key
  }
  return null
}

/**
 * The user message just sent: the feed's last user message changed (its reply may have come in the same batch). The
 * feed then follows the end again even if the user had scrolled up. Null on the first render and when a whole history
 * arrives at once.
 */
export function sentMessage(prev: readonly FeedBlock[] | null, next: readonly FeedBlock[]): string | null {
  if (!prev || (prev.length === 0 && next.length > 1)) return null
  const key = lastUserKey(next)
  return key !== null && key !== lastUserKey(prev) ? key : null
}


/** A path as `withPaths` writes it (main/gui/launch.ts). Two segments at least, so a slash command is not one. */
const SENT_PATH = /^\/[^/\s]+\/./

/**
 * The files sent with a message (PRD F23 v1.284): main appends their absolute paths to the text, a blank line before
 * them, or sends them alone. Splits off exactly that trailing block; any other text comes back unchanged. The block is
 * only a candidate: typed paths look the same (`userParts` asks what exists).
 */
export function sentFiles(text: string): { text: string; files: string[] } {
  const whole = text.trimEnd()
  // Most messages end in words: tell by the last line before splitting a long one.
  if (!SENT_PATH.test(whole.slice(whole.lastIndexOf('\n') + 1))) return { text, files: [] }
  const blank = whole.lastIndexOf('\n\n')
  const files = whole.slice(blank < 0 ? 0 : blank + 2).split('\n')
  if (!files.every((line) => SENT_PATH.test(line))) return { text, files: [] }
  return { text: blank < 0 ? '' : whole.slice(0, blank), files }
}

/** The text with the files after it again, as `withPaths` writes them: what an edit of such a message sends. */
export function withSentFiles(text: string, files: readonly string[]): string {
  if (files.length === 0) return text
  return text.trim() ? `${text}\n\n${files.join('\n')}` : files.join('\n')
}

/**
 * What a user message draws: its words, the pictures over the bubble, and the other files as chips under them. When
 * none of the paths at its end is known to exist, they were typed (`/api/users`): the text stays as it is.
 */
export function userParts(
  item: Extract<ChatItem, { kind: 'user' }>,
  kindOf: (path: string) => FileKind | undefined = () => undefined
): { text: string; pictures: string[]; files: string[]; sent: string[] } {
  const found = sentFiles(item.text)
  const typed = found.files.every((path) => kindOf(path) === 'missing')
  const { text, files: sent } = typed ? { text: item.text, files: [] } : found
  return {
    text,
    pictures: [...(item.attachments ?? []), ...sent.filter((path) => thumbnailUrl(path) !== null)],
    files: sent.filter((path) => thumbnailUrl(path) === null),
    sent
  }
}

/** A message just sent, drawn at once while the agent has not echoed it yet (Claude replays it only once it takes it). */
export interface PendingSend {
  id: string
  text: string
  /** User messages in the feed when it was sent: one more means the agent's own copy arrived. */
  users: number
  at: number
  /** The files sent with it, for the thumbnails (Figma 71A) and file chips (130A) over the bubble. */
  attachments?: readonly string[]
  /** Figma 98: where its first line was in the composer (client px), for the bubble to fly from. */
  from?: Point
}

export interface Point {
  x: number
  y: number
}

export const userCount = (items: readonly ChatItem[]): number => items.reduce((n, item) => (item.kind === 'user' ? n + 1 : n), 0)

/** The feed's items with the message just sent at the end, until the agent's copy of it is there. */
export function withPendingSend(items: readonly ChatItem[], pending: PendingSend | null): readonly ChatItem[] {
  if (!pending || userCount(items) > pending.users) return items
  const pictures = (pending.attachments ?? []).filter((path) => thumbnailUrl(path) !== null)
  // The other files go into the text as main will write them, so the message looks the same once the agent's copy is there.
  const text = withSentFiles(pending.text, (pending.attachments ?? []).filter((path) => thumbnailUrl(path) === null))
  const sent = { kind: 'user' as const, id: pending.id, at: pending.at, text, images: pictures.length }
  return [...items, pictures.length > 0 ? { ...sent, attachments: pictures } : sent]
}

/**
 * The blocks that start the agent's part of a turn (Figma 51A): the first non-user block after a user message, or at
 * the top of the feed. The agent's mark sits beside it; the rest of the turn lines up after it.
 */
export function turnStarts(blocks: readonly FeedBlock[]): Set<string> {
  const starts = new Set<string>()
  let afterUser = true
  for (const block of blocks) {
    const user = block.kind === 'item' && block.item.kind === 'user'
    if (!user && afterUser) starts.add(block.key)
    afterUser = user
  }
  return starts
}

/**
 * Figma 54B: the last block of each finished agent turn that has words, with the turn's Markdown (its text blocks, a
 * blank line apart) and when its last block came. The turn still going on (`ongoing`) has none yet.
 */
export function turnEnds(blocks: readonly FeedBlock[], ongoing: boolean): Map<string, { text: string; at: number }> {
  const ends = new Map<string, { text: string; at: number }>()
  let texts: string[] = []
  let last: { key: string; at: number } | null = null
  const close = (): void => {
    if (last && texts.length > 0) ends.set(last.key, { text: texts.join('\n\n'), at: last.at })
    texts = []
    last = null
  }
  for (const block of blocks) {
    if (block.kind === 'item' && block.item.kind === 'user') {
      close()
      continue
    }
    if (block.kind === 'item' && block.item.kind === 'text') texts.push(block.item.text)
    last = { key: block.key, at: block.kind === 'steps' ? block.items[block.items.length - 1]!.at : block.item.at }
  }
  if (!ongoing) close()
  return ends
}

/** The streamed block starts the agent's part of the turn when nothing of it is in the feed yet. */
export function liveStartsTurn(blocks: readonly FeedBlock[]): boolean {
  const last = blocks[blocks.length - 1]
  return !last || (last.kind === 'item' && last.item.kind === 'user')
}

/**
 * Figma 91: the run row at the end of a running turn — from the moment the message is sent until the turn ends, what
 * the agent does now and how long the turn has run. The step running now (`tool`) is drawn in it rather than as a row
 * of its own, except a subagent or a workflow, which open where they are (the row reads 思考中 then); a subagent's
 * own calls stay under their row. Away while the agent writes (the caret shows it), while a card waits for the user and
 * when no turn runs.
 */
export interface RunRow {
  tool: Extract<ChatItem, { kind: 'tool' }> | null
  since: number
}

export function runRowOf(state: Pick<GuiState, 'live' | 'busy' | 'busySince'> & { items: readonly ChatItem[]; prompts: readonly GuiPrompt[] }): RunRow | null {
  if (!state.busy || state.prompts.length > 0 || state.live?.kind === 'text') return null
  let last: ChatItem | undefined
  let sent = 0
  for (let i = state.items.length - 1; i >= 0; i--) {
    const item = state.items[i]!
    if (item.kind === 'user') {
      sent = item.at
      break
    }
    if (!last && !('parent' in item && item.parent !== undefined)) last = item
  }
  const tool = last?.kind === 'tool' && last.state === 'running' && !isSubagentTool(last.name) && !isWorkflowTool(last.name) ? last : null
  return { tool, since: state.busySince ?? sent }
}

/** Figma 91D: how long a turn has run — tenths under a minute (`4.3s`), then `1m 05s`, then `1h 02m`. */
export function runClock(ms: number): string {
  const t = Math.max(0, ms)
  if (t < 60_000) return `${(Math.floor(t / 100) / 10).toFixed(1)}s`
  const s = Math.floor(t / 1000)
  if (s < 3600) return `${Math.floor(s / 60)}m ${String(s % 60).padStart(2, '0')}s`
  return `${Math.floor(s / 3600)}h ${String(Math.floor(s / 60) % 60).padStart(2, '0')}m`
}

/**
 * A user message as the Markdown its bubble shows (Figma 51A): what the composer sent, with each line break kept — a
 * text area's lines are not paragraphs — except inside a fenced code block, where lines stay as they are.
 */
const BLOCK_START = /^\s*([-*+]\s|\d+[.)]\s|>|#{1,6}\s|`{3,}|~{3,})/

export function userMarkdown(text: string): string {
  let fence: string | null = null
  return text
    .split('\n')
    .map((line, i, lines) => {
      const open = /^\s*(`{3,}|~{3,})/.exec(line)
      if (fence === null && open) fence = open[1]!
      else if (fence !== null && line.trim().startsWith(fence)) {
        fence = null
        return line
      }
      const next = lines[i + 1]
      // A trailing backslash is a line break only when the next line goes on with the same paragraph.
      const goesOn = next !== undefined && next.trim() !== '' && !BLOCK_START.test(next)
      return fence === null && line.trim() !== '' && goesOn ? `${line}\\` : line
    })
    .join('\n')
}

/**
 * A user bubble. Wavi's own messages (`[Wavi 派活报告] …`, PRD F21) carry their header as a small first line
 * (Figma 49″C, the dispatch report).
 */
export function userBubble(text: string): { header: string | null; body: string } {
  if (!looksLikeReport(text)) return { header: null, body: text }
  const trimmed = text.trimStart()
  const end = trimmed.indexOf(']')
  if (end < 0) return { header: null, body: text }
  return { header: trimmed.slice(1, end), body: trimmed.slice(end + 1).replace(/^\s+/, '') }
}

/** Figma 96A: lines of a long message of yours shown before 「展开」. */
export const FOLD_ROWS = 10

/**
 * Whether a message of yours `height` tall (its whole body, in px) opens folded to its first `rows` lines of `line`
 * px: only when that hides 3 lines or more, so 「展开」 never opens onto one or two. 0 (not laid out yet) never folds.
 */
export function foldsMessage(height: number, line: number, rows: number): boolean {
  return line > 0 && height >= (rows + 3) * line - 1
}

/** Figma 98D: the most lines a sent message flies with; a longer one fades in where it lands. */
export const FLIGHT_ROWS = 6

export type Flight = { kind: 'fly'; dx: number; dy: number } | { kind: 'fade' }

/**
 * Figma 98: how a message of yours that just left the composer comes in. Its first line was at `from`; laid out in the
 * feed it starts at `to`, its words `height` tall in lines of `line` px. It flies (dx / dy: from where it lands back to
 * where it left) when it has words, is laid out and is no longer than FLIGHT_ROWS lines; otherwise, and when motion is
 * reduced, it fades in where it lands.
 */
export function flightOf(from: Point, to: Point, height: number, line: number, reduced: boolean): Flight {
  if (reduced || line <= 0 || height <= 0 || height > FLIGHT_ROWS * line + 1) return { kind: 'fade' }
  return { kind: 'fly', dx: from.x - to.x, dy: from.y - to.y }
}

/** 「思考了 8s」 (rounded up to whole seconds; minutes past a minute), or 「思考了」 when the agent gave no duration. */
export function thinkingLabel(ms: number | undefined): string {
  if (ms === undefined || !Number.isFinite(ms) || ms < 0) return pick(M).thought
  const seconds = Math.max(1, Math.round(ms / 1000))
  return fill(pick(M).thoughtFor, { time: seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 60)}m ${seconds % 60}s` })
}

/** Tools whose result line is worth a summary under the row (Figma: Grep's 「14 处 · 6 个文件」, Bash's last words). */
// A web search's results are listed when it is opened (Figma 90B), not summed up by its first line.
const SUMMARY_SKIP: ReadonlySet<string> = new Set(['Read', 'Edit', 'MultiEdit', 'Write', 'NotebookEdit', 'TodoWrite', 'Plan', 'WebSearch'])

/** A tool row's icon, by name; Feed draws it (the model stays free of React). */
export type ToolIcon = 'file-text' | 'file-plus' | 'pencil' | 'terminal' | 'stop' | 'search' | 'folder-search' | 'globe' | 'bot' | 'list-todo' | 'sparkles' | 'clipboard-list' | 'trash' | 'move-right' | 'brain' | 'toggle' | 'image' | 'wrench'

/**
 * Figma 59J: what a tool row says — its icon and a Chinese verb, by the tool's name. Claude's tools; Codex's shell,
 * patch and search calls (named Bash / Edit / WebSearch by its parsers); the ACP tool kinds (acp.ts). Any other tool
 * (MCP, an agent's own) is a wrench with its own name.
 */
export const TOOL_ICONS: Readonly<Record<keyof (typeof M)['zh']['verbs'], ToolIcon>> = {
  Read: 'file-text',
  Edit: 'pencil',
  MultiEdit: 'pencil',
  Write: 'file-plus',
  NotebookEdit: 'pencil',
  Bash: 'terminal',
  BashOutput: 'terminal',
  KillShell: 'stop',
  Grep: 'search',
  Glob: 'folder-search',
  WebFetch: 'globe',
  WebSearch: 'globe',
  Agent: 'bot',
  Task: 'bot',
  // Codex's collab agent call (codex-app-server.ts).
  Subagent: 'bot',
  TodoWrite: 'list-todo',
  // Codex's and ACP agents' plan (codex-app-server.ts, acp.ts).
  Plan: 'list-todo',
  Skill: 'sparkles',
  ExitPlanMode: 'clipboard-list',
  Delete: 'trash',
  Move: 'move-right',
  Search: 'search',
  Think: 'brain',
  Fetch: 'globe',
  Mode: 'toggle',
  // Codex's image view and image generation items (codex-app-server.ts).
  ViewImage: 'image',
  ImageGeneration: 'image',
  Tool: 'wrench'
}

/** A known tool's icon and verb (own keys only: a tool named `constructor` is not Object's); undefined for any other. */
function toolWords(name: string): readonly [ToolIcon, string] | undefined {
  if (!Object.hasOwn(TOOL_ICONS, name)) return undefined
  const known = name as keyof typeof TOOL_ICONS
  return [TOOL_ICONS[known], pick(M).verbs[known]]
}

export interface ToolView {
  status: SessionStatus
  name: string
  /** Figma 59J: icon · verb · target (`arg`). */
  icon: ToolIcon
  verb: string
  arg: string
  /** Edit / Write: `+N −M` (each part only when non-zero). */
  added?: number
  removed?: number
  /** 「等你确认」 at the row's end while the agent waits on a permission for it (Figma 49″E). */
  waiting: boolean
  /** The first line of what it printed, under the row (only once it finished). */
  summary?: string
  /** It has something to open: output or a diff. */
  expandable: boolean
  /** What it printed, as shown and copied: without terminal escape codes. */
  output?: string
  /** A shell call's whole command: the expanded output starts with `$ <command>` (Figma 59J). */
  command?: string
  /** `exit N` at the row's end: only a failed call with a non-zero code the agent reported (Codex). */
  exit?: number
}

// A command's output as text alone: shown in the summary and copied. The model keeps the escape codes; the expanded
// output draws their colors (ansi.ts).
export const plainOutput = (text: string): string => text.replace(ESCAPES, '').replace(CUT_ESCAPE, '…')

/** A tool's icon, without reading what it printed (a group's summary row shows its first call's). */
export const toolIcon = (name: string): ToolIcon => toolWords(name)?.[0] ?? 'wrench'

export function toolView(item: Extract<ChatItem, { kind: 'tool' }>, waiting: boolean): ToolView {
  const status: SessionStatus = waiting ? 'needs_you' : item.state === 'running' ? 'running' : item.state === 'error' ? 'error' : 'done_unread'
  const output = item.output === undefined ? undefined : plainOutput(item.output)
  const firstLine = output
    ?.split('\n')
    .map((line) => line.trim())
    .find((line) => line !== '')
  const icon = toolIcon(item.name)
  const verb = toolWords(item.name)?.[1] ?? item.name
  // Without output a command is worth opening only when the row shows less of it (its lines, its length).
  const hidden = item.input !== undefined && item.input.trim() !== item.arg
  // A change to several files counts all of them.
  const files = item.files ?? (item.diff ? [item.diff] : [])
  const added = files.reduce((n, f) => n + f.added, 0)
  const removed = files.reduce((n, f) => n + f.removed, 0)
  return {
    status,
    name: item.name,
    icon,
    verb,
    arg: item.arg,
    ...(added > 0 ? { added } : {}),
    ...(removed > 0 ? { removed } : {}),
    waiting,
    ...(item.state !== 'running' && firstLine && !SUMMARY_SKIP.has(item.name) ? { summary: firstLine } : {}),
    expandable: !!item.diff || !!output?.trim() || hidden || !!item.todos?.length || !!item.links?.length,
    ...(output !== undefined ? { output } : {}),
    ...(item.input ? { command: item.input } : {}),
    ...(item.state === 'error' && item.exit !== undefined && item.exit !== 0 ? { exit: item.exit } : {})
  }
}

// --- tool groups (Figma 70′B / 70C) --------------------------------------------------------------------------------

/** Calls that ask the user (a question, a plan to approve): like a call waiting on a permission, never folded. */
const ASKS_YOU: ReadonlySet<string> = new Set(['AskUserQuestion', 'ExitPlanMode'])

/** A run of steps as drawn: a row, or the steps folded into one summary row (`key` stays while the group grows). */
export type StepPart = { kind: 'step'; item: StepItem } | { kind: 'group'; key: string; items: StepItem[] }

/** Figma 138A2: a call that changed files and did not fail. Its row is its own, with the change shown under it. */
export const isEditStep = (item: StepItem): boolean => item.kind === 'tool' && item.state !== 'error' && !!(item.files?.length || item.diff)

/**
 * Figma 119 (PRD v1.266): the steps between two of the agent's words — calls and thinking — fold into one summary row. A
 * subagent's row, a question or plan the agent asks, and what `apart` says (the call waiting on a permission, the
 * dispatch graph) are never folded: they split the run. An edit (isEditStep) splits it too, as a group of one.
 */
export function stepParts(items: readonly StepItem[], apart: (item: StepItem) => boolean): StepPart[] {
  const parts: StepPart[] = []
  let run: StepItem[] = []
  const flush = (): void => {
    if (run.length > 0) parts.push({ kind: 'group', key: `group-${run[0]!.id}`, items: run })
    run = []
  }
  for (const item of items) {
    if (item.kind === 'tool' && (isSubagentTool(item.name) || ASKS_YOU.has(item.name) || apart(item))) {
      flush()
      parts.push({ kind: 'step', item })
    } else if (isEditStep(item)) {
      flush()
      parts.push({ kind: 'group', key: `group-${item.id}`, items: [item] })
    } else run.push(item)
  }
  flush()
  return parts
}

/**
 * What a group's summary says of each kind of call, by the tool's name (the same names `TOOL_ICONS` reads, so every
 * agent's): `distinct` counts files or pages, not calls. Any other tool (MCP, an agent's own) is 用了 <name> N 次.
 */
export const GROUP_WORDS: Readonly<Record<string, { kind: GroupKind; distinct?: true }>> = (() => {
  const run = { kind: 'run' } as const
  const read = { kind: 'read', distinct: true } as const
  const edit = { kind: 'edit', distinct: true } as const
  const search = { kind: 'search' } as const
  const fetch = { kind: 'fetch', distinct: true } as const
  const todo = { kind: 'todo' } as const
  return {
    Bash: run,
    BashOutput: { kind: 'output' },
    KillShell: { kind: 'stop' },
    Read: read,
    Edit: edit,
    MultiEdit: edit,
    NotebookEdit: edit,
    Write: { kind: 'write', distinct: true },
    Delete: { kind: 'delete', distinct: true },
    Move: { kind: 'move', distinct: true },
    Grep: search,
    Glob: search,
    Search: search,
    WebSearch: { kind: 'web-search' },
    WebFetch: fetch,
    Fetch: fetch,
    TodoWrite: todo,
    Plan: todo,
    Skill: { kind: 'skill', distinct: true },
    Think: { kind: 'think' },
    Mode: { kind: 'mode' },
    Tool: { kind: 'tool' }
  }
})()

export interface GroupView {
  /**
   * Two or more calls: 「读取了 2 个文件，运行了 1 条命令」, each kind once, in the order it first came. One call: its
   * 「动词 目标」. Thinking alone: 「思考了 3s」. Thinking is never counted.
   */
  text: string
  /** The only call, when there is one: the row draws its verb and target apart, and opens to what it shows. */
  call?: { item: Extract<ChatItem, { kind: 'tool' }>; verb: string; arg: string }
  /** Of two or more, the last call still running (Figma 119D), after the summary; none when all are done. */
  live?: { verb: string; arg: string }
  /** Calls that failed: 「N 个失败」 at the row's end. */
  failed: number
  /** Edits' `+N −M` over the group (each part only when non-zero). */
  added?: number
  removed?: number
}

const verbOf = (name: string): string => toolWords(name)?.[1] ?? name

/** What the summary says of one kind of call: `n` of them (files or pages for a `distinct` kind), `args` their targets. */
function groupSay(kind: GroupKind, n: number, args: readonly string[]): string {
  const m = pick(M)
  if (kind === 'skill' && n === 1 && args[0]) return fill(m.skillOne, { arg: args[0] })
  return fill((n === 1 ? m.groupOne[kind] : undefined) ?? m.group[kind], { n })
}

/** The 「N 个失败」 at a summary row's end. */
export const failedLabel = (count: number): string => fill(pick(M).failed, { n: count })

export function groupView(items: readonly StepItem[]): GroupView {
  const m = pick(M)
  const kinds = new Map<string, { say(n: number, args: readonly string[]): string; distinct: boolean; calls: number; args: Set<string> }>()
  const calls: Extract<ChatItem, { kind: 'tool' }>[] = []
  let thought: number | undefined
  let live: GroupView['live']
  let failed = 0
  let added = 0
  let removed = 0
  for (const item of items) {
    if (item.kind !== 'tool') {
      if (item.ms !== undefined) thought = (thought ?? 0) + item.ms
      continue
    }
    calls.push(item)
    const words = Object.hasOwn(GROUP_WORDS, item.name) ? GROUP_WORDS[item.name] : undefined
    const key = words?.kind ?? `other:${item.name}`
    let kind = kinds.get(key)
    if (!kind) {
      const say = words ? (n: number, args: readonly string[]) => groupSay(words.kind, n, args) : (n: number) => fill(n === 1 ? m.otherToolOne : m.otherTool, { name: item.name, n })
      kinds.set(key, (kind = { say, distinct: !!words?.distinct, calls: 0, args: new Set() }))
    }
    kind.calls++
    const files = item.files ?? (item.diff ? [item.diff] : [])
    for (const arg of files.length > 0 ? files.map((f) => f.path) : [item.arg]) kind.args.add(arg)
    for (const file of files) {
      added += file.added
      removed += file.removed
    }
    if (item.state === 'error') failed++
    if (item.state === 'running') live = { verb: verbOf(item.name), arg: item.arg }
  }
  const counts = { failed, ...(added > 0 ? { added } : {}), ...(removed > 0 ? { removed } : {}) }
  if (calls.length === 0) return { text: thinkingLabel(thought), ...counts }
  if (calls.length === 1) {
    const item = calls[0]!
    const verb = verbOf(item.name)
    return { text: `${verb} ${item.arg}`.trim(), call: { item, verb, arg: item.arg }, ...counts }
  }
  const text = [...kinds.values()].map((k) => k.say(k.distinct ? k.args.size : k.calls, [...k.args])).join(m.groupSeparator)
  return { text, ...(live ? { live } : {}), ...counts }
}

/**
 * The tool words the iPhone app draws a chat's rows with (PRD v1.266 ⑦), in the current language; icons and group kinds
 * are `TOOL_ICONS` and `GROUP_WORDS`. `{n}`, `{arg}`, `{name}` and `{time}` are places to fill.
 */
export function phoneToolWords(): {
  verbs: Readonly<Record<string, string>>
  group: Readonly<Record<string, string>>
  /** The kinds whose one is said another way than `group` with 1 (none in Chinese). */
  groupOne: Readonly<Record<string, string>>
  skillOne: string
  otherTool: string
  otherToolOne: string
  separator: string
  thought: string
  thoughtFor: string
  failed: string
} {
  const m = pick(M)
  return { verbs: m.verbs, group: m.group, groupOne: m.groupOne, skillOne: m.skillOne, otherTool: m.otherTool, otherToolOne: m.otherToolOne, separator: m.groupSeparator, thought: m.thought, thoughtFor: m.thoughtFor, failed: m.failed }
}

/**
 * Figma 59J: the task list shown above the composer — the conversation's latest one, while something in it is left
 * (hidden once every task is done, or when it is empty). A subagent's own list is not the conversation's.
 */
export function currentTodos(items: readonly ChatItem[]): readonly ChatTodo[] | null {
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i]!
    if (item.kind !== 'tool' || !item.todos || item.parent !== undefined) continue
    return item.todos.some((t) => t.status !== 'completed') ? item.todos : null
  }
  return null
}

/** The card's 「2 / 4」. */
export function todoProgress(todos: readonly ChatTodo[]): { done: number; total: number } {
  return { done: todos.filter((t) => t.status === 'completed').length, total: todos.length }
}

/** A task's mark: done ✓, the one in progress turning, the rest a ring. */
export const todoStatus = (status: ChatTodo['status']): SessionStatus => (status === 'completed' ? 'done_unread' : status === 'in_progress' ? 'running' : 'idle')

/**
 * The tool row a pending permission belongs to: the last tool still running, while one is asked about. A subagent's
 * call is in the list after its Agent row, so a subagent asking marks its own row; the Agent row stays running. A task
 * list row (TodoWrite, Plan) can come after the asking tool and is passed over.
 */
export function waitingToolId(items: readonly ChatItem[], prompts: readonly GuiPrompt[]): string | null {
  if (!prompts.some((p) => p.kind === 'permission')) return null
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i]!
    if (item.kind === 'tool' && !item.todos) return item.state === 'running' ? item.id : null
  }
  return null
}

// --- cards (Figma 49″D–F) ------------------------------------------------------------------------------------------

/** 49″E: 拒绝 (⎋) · 总是允许 · 允许 (↵), whatever the agent called its options. Absent ones are not drawn. */
export interface PermissionButtons {
  reject?: GuiPermissionOption
  always?: GuiPermissionOption
  allow?: GuiPermissionOption
}

export function permissionButtons(options: readonly GuiPermissionOption[]): PermissionButtons {
  const first = (kind: GuiPermissionOption['kind']) => options.find((o) => o.kind === kind)
  const reject = first('reject_once') ?? first('reject_always')
  const always = first('allow_always')
  const allow = first('allow_once')
  return { ...(reject ? { reject } : {}), ...(always ? { always } : {}), ...(allow ? { allow } : {}) }
}

/** What ↵ answers on a permission card: 允许, else 总是允许 when that is all the agent offers. */
export const permissionPrimary = (buttons: PermissionButtons): GuiPermissionOption | undefined => buttons.allow ?? buttons.always

/** The agent as a card names it (Figma 49″E 「Claude 要运行一条命令」): the product name without its CLI suffix. */
export const shortAgentName = (label: string): string => label.replace(/\s+(Code|CLI)$/i, '')

/**
 * What a permission card shows between its title and buttons (Figma 59I): each file the change touches (with its
 * header), and the detail line above them unless it only names one of those files (Claude's Edit: the path).
 */
export function permissionBody(prompt: Extract<GuiPrompt, { kind: 'permission' }>): { files: FileDiff[]; detail: string | null } {
  const files = prompt.files ?? (prompt.diff ? [prompt.diff] : [])
  const detail = prompt.detail && !files.some((f) => f.path === prompt.detail) ? prompt.detail : null
  return { files, detail }
}

/** The permission card's title (「Claude 要运行一条命令」): what the tool does, by its name. */
export function permissionTitle(agentLabel: string, tool: string): string {
  const m = pick(M)
  switch (tool) {
    case 'Bash':
    case 'commandExecution':
    case 'execute':
      return m.wantsRun(agentLabel)
    case 'Edit':
    case 'MultiEdit':
    case 'Write':
    case 'NotebookEdit':
    case 'fileChange':
    case 'edit':
      return m.wantsEdit(agentLabel)
    case 'Read':
    case 'read':
      return m.wantsRead(agentLabel)
    case 'WebFetch':
    case 'WebSearch':
    case 'fetch':
      return m.wantsNetwork(agentLabel)
    default:
      return tool ? m.wantsTool(agentLabel, tool) : m.wantsConfirm(agentLabel)
  }
}

/**
 * 49″D: the plan's title (its first heading's name, without a 「计划：」 of its own: the card's label already says
 * 「等你确认计划」, as on the phone, Figma 100) and the rest as the body; 「计划」 when it names itself nothing.
 */
export function planParts(plan: string): { title: string; body: string } {
  const m = pick(M)
  const lines = plan.replace(/\r\n/g, '\n').split('\n')
  const at = lines.findIndex((line) => line.trim() !== '')
  if (at < 0) return { title: m.plan, body: '' }
  const first = lines[at]!.trim()
  const heading = /^#{1,6}\s+(.*)$/.exec(first)
  if (!heading) return { title: m.plan, body: lines.slice(at).join('\n').trim() }
  // The agent's own heading, in either language (Claude writes the plan in the user's).
  // eslint-disable-next-line no-restricted-syntax -- matches agent output (a 计划: heading), not UI text
  const name = heading[1]!.replace(/^(?:计划[:：]|Plan:)\s*/i, '').trim()
  return { title: name || m.plan, body: lines.slice(at + 1).join('\n').trim() }
}

/** A question card's choice: an option by index, or 其他… with what the user typed. */
export type QuestionChoice = { kind: 'option'; indexes: number[] } | { kind: 'other'; text: string }

/** The answer to one question: the option labels (several joined with 「, 」), or the text typed after 其他…. */
export function questionAnswer(question: GuiQuestion, choice: QuestionChoice | undefined): string | null {
  if (!choice) return null
  if (choice.kind === 'other') return choice.text.trim() || null
  const labels = choice.indexes
    .slice()
    .sort((a, b) => a - b)
    .map((i) => question.options[i]?.label)
    .filter((label): label is string => !!label)
  return labels.length > 0 ? labels.join(', ') : null
}

/** Picking option `index` (or 其他…, index = options.length): one question replaces, a multi-select toggles. */
export function pickChoice(question: GuiQuestion, current: QuestionChoice | undefined, index: number): QuestionChoice {
  if (index >= question.options.length) return { kind: 'other', text: current?.kind === 'other' ? current.text : '' }
  if (!question.multiSelect) return { kind: 'option', indexes: [index] }
  const picked = current?.kind === 'option' ? current.indexes : []
  return { kind: 'option', indexes: picked.includes(index) ? picked.filter((i) => i !== index) : [...picked, index] }
}

/** Every question's answer keyed by its text, as the agent asked (Claude's AskUserQuestion); null while one is open. */
export function questionAnswers(questions: readonly GuiQuestion[], choices: readonly (QuestionChoice | undefined)[]): Record<string, string> | null {
  const answers: Record<string, string> = {}
  for (const [i, question] of questions.entries()) {
    const answer = questionAnswer(question, choices[i])
    if (answer === null) return null
    answers[question.question] = answer
  }
  return answers
}

export type CardKey = { type: 'primary' } | { type: 'dismiss' } | { type: 'pick'; index: number } | { type: 'move'; delta: number } | null

/**
 * A key pressed while a card waits (it is answered from the keyboard wherever the focus is in the chat, except while
 * typing in the composer or 其他…): ↵ the primary button, ⎋ 拒绝 / 跳过, 1–9 an option, ↑↓ move between options.
 */
export function cardKey(event: { key: string; metaKey: boolean; ctrlKey: boolean; altKey: boolean; shiftKey: boolean; repeat: boolean; isComposing: boolean }, typing: boolean): CardKey {
  if (event.isComposing || event.metaKey || event.ctrlKey || event.altKey) return null
  // ⇧⏎ is a new line; a key held down must not answer the card that follows the one it answered.
  if (event.key === 'Enter' && event.shiftKey) return null
  if (event.repeat && (event.key === 'Enter' || event.key === 'Escape')) return null
  if (event.key === 'Escape') return { type: 'dismiss' }
  if (typing) return null
  if (event.key === 'Enter') return { type: 'primary' }
  if (/^[1-9]$/.test(event.key)) return { type: 'pick', index: Number(event.key) - 1 }
  if (event.key === 'ArrowDown') return { type: 'move', delta: 1 }
  if (event.key === 'ArrowUp') return { type: 'move', delta: -1 }
  return null
}

// --- the composer (Figma 49″C, 49′C, 49′E) ------------------------------------------------------------------------

export type ComposerAction = 'send' | 'newline' | 'menu-up' | 'menu-down' | 'menu-pick' | 'menu-close' | 'stop' | null

/**
 * What a key in the composer does: ⏎ sends, ⇧⏎ is a newline (in a list a new item, Composer), ⎋ stops a running turn.
 * In a code block ⏎ is a newline too (Figma 50, as in Slack and T3 Code); ⌘⏎ sends from anywhere. While the `/` menu is open ↑↓ move, ⏎ / ⇥
 * pick, ⎋ closes it. A key that ends an input method's composition (keyCode 229, or `isComposing`) belongs to the input
 * method: the Enter that commits a pinyin word must not send.
 */
export function composerKey(
  event: { key: string; shiftKey: boolean; metaKey: boolean; ctrlKey: boolean; altKey: boolean; isComposing: boolean; keyCode: number },
  state: { menuOpen: boolean; busy: boolean; inCode?: boolean }
): ComposerAction {
  if (event.isComposing || event.keyCode === 229) return null
  if (state.menuOpen) {
    if (event.key === 'ArrowUp') return 'menu-up'
    if (event.key === 'ArrowDown') return 'menu-down'
    if ((event.key === 'Enter' && !event.shiftKey) || event.key === 'Tab') return 'menu-pick'
    if (event.key === 'Escape') return 'menu-close'
  }
  if (event.key === 'Enter') {
    if (event.metaKey && !event.shiftKey) return 'send'
    if (event.shiftKey || event.altKey || state.inCode) return 'newline'
    if (event.ctrlKey) return null
    return 'send'
  }
  if (event.key === 'Escape' && state.busy) return 'stop'
  return null
}

/** What follows `/` while the draft is a command being typed (`/re`), else null: the menu shows only then. */
export function slashQuery(draft: string): string | null {
  const match = /^\/(\S*)$/.exec(draft)
  return match ? match[1]! : null
}

/** Figma 59H: the `/` menu's groups — 命令, then Skills — each with where it starts in the keys' order. */
export interface SlashGroup {
  title: string
  commands: GuiCommand[]
  /** The index of its first entry in the menu's order (commands, then skills). */
  start: number
}

export function slashGroups(matches: readonly GuiCommand[]): SlashGroup[] {
  const commands = matches.filter((c) => c.kind !== 'skill')
  const skills = matches.filter((c) => c.kind === 'skill')
  const groups: SlashGroup[] = []
  if (commands.length > 0) groups.push({ title: pick(M).commands, commands, start: 0 })
  if (skills.length > 0) groups.push({ title: 'Skills', commands: skills, start: commands.length })
  return groups
}

/** The draft once a command is picked: `/name ` (its argument follows). */
export const pickCommand = (command: GuiCommand): string => `/${command.name} `

/**
 * An attachment drawn as a 64 px thumbnail (Figma 50C): the `file://` URL of a picture the app can show (the types the
 * agents take as images, §6.9), else null and it stays a name. HEIC is neither.
 */
export function thumbnailUrl(path: string): string | null {
  if (!/\.(png|jpe?g|gif|webp)$/i.test(path)) return null
  return `file://${path.split('/').map(encodeURIComponent).join('/')}`
}

/** Appends inserted text to a draft on its own, separated by a space or newline from what is there. */
export function appendToDraft(draft: string, text: string): string {
  if (!draft) return text
  return /\s$/.test(draft) ? `${draft}${text}` : `${draft} ${text}`
}

/**
 * The pickers in the composer (Figma 65 / 78): model, reasoning effort, 模式 (权限 and 计划 in one list, with 快速 and
 * Ultracode as switches under it), then every other option (the agent's own mode, …), each its own button.
 */
export interface PickerButton {
  key: string
  label: string
  options: GuiConfigOption[]
  /** 快速 / Ultracode on their own (an agent without a 模式 button): a switch, pressed while on, not a menu. */
  toggle?: { on: boolean }
  /** 模式 (Figma 65): 询问 / 接受编辑 / 自动 / 计划 as one list; `current` is 'plan' while planning. */
  mode?: { current: ModeChoice; choices: { value: ModeChoice; label: string }[] }
  /** Figma 78: 快速, then Ultracode, as switch rows under the 模式 list — only the ones the agent offers. */
  switches?: PickerSwitch[]
  /** Why the option, though chosen, is not taking effect (the button's tooltip). */
  hint?: string
}

/** 快速 or Ultracode under the 模式 list (Figma 78A): on while `option.current` is 'on'. */
export interface PickerSwitch {
  option: GuiConfigOption
  on: boolean
  /** Why it is on but not taking effect (the row's tooltip). */
  hint?: string
}

export type ModeChoice = GuiPermission | 'plan'

const currentLabel = (option: GuiConfigOption): string => option.values.find((v) => v.value === option.current)?.label ?? option.current
const isSwitch = (option: GuiConfigOption): boolean => option.category === 'fast' || option.category === 'ultracode'

export function pickerButtons(config: readonly GuiConfigOption[]): PickerButton[] {
  const pickers = composerPickers(config)
  const model = pickers.find((o) => o.category === 'model')
  const effort = pickers.find((o) => o.category === 'thought_level')
  // 模式 takes the levels even when there is only one (an agent that only asks but has a plan mode).
  const permission = config.find((o) => o.category === 'permission')
  const plan = pickers.find((o) => o.category === 'plan')
  const buttons: PickerButton[] = []
  for (const option of [model, effort]) if (option) buttons.push({ key: option.id, label: currentLabel(option), options: [option] })
  // 快速 before Ultracode (Figma 78A): composerPickers already puts them in that order.
  const switches = pickers.filter(isSwitch)
  const levels = (permission?.values ?? []).filter((v): v is { value: GuiPermission; label: string } => isGuiPermission(v.value))
  const hasMode = levels.length + (plan ? 1 : 0) > 1
  if (hasMode) {
    const planning = plan?.current === 'on'
    const current: ModeChoice = planning ? 'plan' : isGuiPermission(permission?.current) ? permission.current : (levels[0]?.value ?? 'ask')
    const choices = [...levels, ...(plan ? [{ value: 'plan' as const, label: plan.label }] : [])]
    buttons.push({
      key: [permission, plan].flatMap((o) => (o ? [o.id] : [])).join('+'),
      label: choices.find((c) => c.value === current)?.label ?? current,
      options: [permission, plan].filter((o): o is GuiConfigOption => !!o),
      mode: { current, choices },
      ...(switches.length > 0 ? { switches: switches.map((o) => ({ option: o, on: o.current === 'on', ...(o.hint ? { hint: o.hint } : {}) })) } : {})
    })
  }
  for (const option of pickers) {
    if (option === model || option === effort || option.category === 'permission' || option === plan) continue
    if (isSwitch(option)) {
      if (!hasMode) buttons.push({ key: option.id, label: option.label, options: [option], toggle: { on: option.current === 'on' }, ...(option.hint ? { hint: option.hint } : {}) })
    } else buttons.push({ key: option.id, label: currentLabel(option), options: [option] })
  }
  return buttons
}


/**
 * Figma 65: the picker changes a 模式 choice sends, in order. Leaving 计划 sends the level first — Claude and Grok keep
 * it as where plan off returns — then plan off.
 */
export function modeChanges(choice: ModeChoice, planning: boolean): [string, string][] {
  if (choice === 'plan') return planning ? [] : [['plan', 'on']]
  return planning ? [['permission', choice], ['plan', 'off']] : [['permission', choice]]
}

/** 「模型」 / 「推理强度」 / 「模式」: the heading of each section of a picker's menu. */
export function pickerSectionTitle(option: GuiConfigOption): string {
  switch (option.category) {
    case 'model':
      return pick(M).model
    case 'thought_level':
      return pick(M).effort
    case 'permission':
      return pick(M).permissions
    case 'mode':
      return pick(M).mode
    default:
      return option.label
  }
}

/** One model of a family (`version` is its number, [] when the label has none). */
export interface ModelVersion {
  value: string
  label: string
  version: readonly number[]
}

/** The models that share a name apart from their version: `versions` newest first, so `versions[0]` is what the family's row shows. */
export interface ModelFamily {
  key: string
  name: string
  versions: readonly ModelVersion[]
}

// The first version number in a label: "4.7" in "Opus 4.7", "5.5" in "GPT-5.5-Codex", "4" in "DeepSeek V4 Pro" (with its V),
// but not the 3 of "o3-mini" (a digit that follows a letter belongs to the name).
const VERSION_TOKEN = /(?<![A-Za-z0-9.])v?(\d{1,3}(?:\.\d+)*)(?![A-Za-z0-9])/i

function compareVersions(a: readonly number[], b: readonly number[]): number {
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    const diff = (a[i] ?? -1) - (b[i] ?? -1)
    if (diff !== 0) return diff
  }
  return 0
}

/**
 * Figma 103C: a model list grouped into families for the picker's menu. The family is the label with its version number
 * removed ("Opus 4.7" → "Opus", "GPT-5.5-Codex" → "GPT-Codex"; case-insensitive); a label with no number is its own family.
 * Families keep the order of their first model in the agent's list; a family's versions go newest first (5.5 over 5 over 4.8).
 */
export function modelFamilies(values: readonly { value: string; label: string }[]): ModelFamily[] {
  const families = new Map<string, { name: string; versions: ModelVersion[] }>()
  for (const { value, label } of values) {
    const token = VERSION_TOKEN.exec(label)
    const name = (token ? label.replace(VERSION_TOKEN, ' ') : label).replace(/([-_ ])[-_ ]+/g, '$1').replace(/^[-_ ]+|[-_ ]+$/g, '')
    const key = name.toLowerCase()
    const version = token?.[1] ? token[1].split('.').map(Number) : []
    const family = families.get(key) ?? { name, versions: [] }
    family.versions.push({ value, label, version })
    families.set(key, family)
  }
  return [...families].map(([key, family]) => ({ key, name: family.name, versions: family.versions.map((v, order) => ({ v, order })).sort((a, b) => compareVersions(b.v.version, a.v.version) || a.order - b.order).map(({ v }) => v) }))
}

/** Steps through a list of `length` items from `index` (wrapping); -1 = none highlighted yet. */
export function stepIndex(index: number, delta: number, length: number): number {
  if (length === 0) return -1
  if (index < 0) return delta > 0 ? 0 : length - 1
  return (index + delta + length) % length
}

/** Figma 59G / 65: nothing said, running or waiting yet — the welcome shows, and the agent and project can change. */
export function chatIsEmpty(state: Pick<GuiState, 'items' | 'live' | 'busy' | 'queued'>): boolean {
  return state.items.length === 0 && state.live === null && !state.busy && state.queued.length === 0
}

/**
 * Figma 65: the agents an empty GUI session can switch to, in 新建会话's order — installed ones that run as GUI (Claude
 * Code and Codex always listed, as there), then the GUI ones still to install (or whose adapter is missing).
 */
export function guiAgentMenu(found: AgentAvailability | null): { installed: CliAgent[]; adapter: CliAgent[]; missing: CliAgent[] } {
  const listed = new Set<string>(listedAgents(found))
  const gui = CLI_AGENTS.filter((id) => AGENT_GUI[id] !== null)
  const kind = (id: CliAgent) => (listed.has(id) ? guiAvailability(id, binaryInstalled(found)).kind : 'missing')
  // Installed, but its GUI needs an adapter (Amp without amp-acp): still the user's agent, with its models.
  return { installed: gui.filter((id) => kind(id) === 'available'), adapter: gui.filter((id) => kind(id) === 'needs-adapter'), missing: gui.filter((id) => kind(id) === 'missing' || kind(id) === 'cli-only') }
}

/** Figma 65: the projects the welcome line steps through, each by its main worktree, in the sidebar's order. */
export function projectChoices(
  projects: readonly { id: string; name: string }[],
  worktrees: readonly { id: string; projectId: string; isMain: boolean; archived?: unknown }[]
): { projectId: string; name: string; worktreeId: string }[] {
  return projects.flatMap((p) => {
    const main = worktrees.find((w) => w.projectId === p.id && w.isMain && w.archived === undefined)
    return main ? [{ projectId: p.id, name: p.name, worktreeId: main.id }] : []
  })
}

/** Wheel deltas as whole steps of `per` px (a trackpad sends many small ones); the rest carries to the next event. */
export function wheelSteps(rest: number, deltaY: number, per = 40): { steps: number; rest: number } {
  const total = rest + deltaY
  const steps = Math.trunc(total / per)
  return { steps, rest: total - steps * per }
}

// --- the pictures of a session (the preview's gallery, Figma 112F / 112G) ----------------------------------------------

/** One picture of the session as the preview lists it: `key` names where it is drawn (see `ImageThumb`), `title` is its source. */
export interface GalleryImage {
  key: string
  path: string
  title: string
}

/** The key of the picture `n` of an item's own pictures (a user's attachments, a tool's or a text's `images`). */
export const imageKey = (itemId: string, n: number): string => `${itemId}:${n}`
/** The key of a picture the agent's Markdown wrote, by the file it names (`markdownImagePath`): the renderer's `src` is percent-encoded, the text's is not, the path is the same. */
export const markdownImageKey = (itemId: string, path: string): string => `${itemId}:md:${path}`

const PICTURE_FILE = /\.(png|jpe?g|gif|webp)$/i
const fileName = (path: string): string => path.slice(path.lastIndexOf('/') + 1)

/**
 * The key of a picture still in the composer: by its path (attached once), so removing another leaves it alone; with
 * the session, as another one on screen may have the same file attached and the focus must return to this one's.
 */
export const draftImageKey = (sessionId: string, path: string): string => `draft:${sessionId}:${path}`

/** The composer's own pictures, in its order: a preview group apart from the session's (PRD F23 v1.258). */
export function draftGalleryOf(sessionId: string, attachments: readonly string[]): GalleryImage[] {
  return attachments.filter((path) => thumbnailUrl(path) !== null).map((path) => ({ key: draftImageKey(sessionId, path), path, title: fileName(path) }))
}

/** `a/./b/../c` → `a/c`; an absolute path stays absolute. */
function normalizePath(path: string): string {
  const out: string[] = []
  for (const part of path.split('/')) {
    if (part === '' || part === '.') continue
    if (part === '..') out.pop()
    else out.push(part)
  }
  return `/${out.join('/')}`
}

const decoded = (text: string): string => {
  try {
    return decodeURIComponent(text)
  } catch {
    return text
  }
}

/**
 * The file a Markdown picture (`![](src)`) names: an absolute path, a `file://` URL, or a path relative to the session's
 * folder, of a type the chat draws. Null for anything else (a remote or data URL, another type, a relative path with
 * no folder to read it against): those show as their alt text, nothing is loaded from the network.
 */
export function markdownImagePath(src: string, cwd: string | undefined): string | null {
  let path: string
  if (/^file:\/\//i.test(src)) {
    try {
      path = decoded(new URL(src).pathname)
    } catch {
      return null
    }
  } else if (/^[a-z][a-z0-9+.-]*:/i.test(src)) return null
  else {
    const plain = decoded(src.split(/[?#]/, 1)[0] ?? '')
    if (plain.startsWith('/')) path = plain
    else if (cwd && plain) path = `${cwd.replace(/\/$/, '')}/${plain}`
    else return null
  }
  const normal = normalizePath(path)
  return PICTURE_FILE.test(normal) ? normal : null
}

/** The `![alt](src)` pictures of a Markdown text, outside code blocks, each `src` once. */
export function markdownImageSources(text: string): string[] {
  const prose = text.replace(/^(```|~~~)[^\n]*\n[\s\S]*?^\1[^\n]*$/gm, '')
  const found: string[] = []
  for (const match of prose.matchAll(/!\[[^\]]*\]\(\s*(<[^>]*>|[^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)/g)) {
    const src = match[1]!.replace(/^<|>$/g, '')
    if (!found.includes(src)) found.push(src)
  }
  return found
}

/**
 * Figma 112G: every picture of the session in feed order, for the preview. A tool's are titled as its row reads (verb ·
 * target), your own and the agent's message pictures by file name, a Markdown picture by the path as written. Markdown
 * pictures of a text come before its own `images`, as they are drawn.
 */
export function galleryOf(items: readonly ChatItem[], cwd: string | undefined, kindOf?: (path: string) => FileKind | undefined): GalleryImage[] {
  const out: GalleryImage[] = []
  // Only files the chat draws; `n` stays the picture's place in its item, as its thumbnail counts it.
  const own = (item: ChatItem, paths: readonly string[], title?: string): void => {
    paths.forEach((path, i) => {
      if (thumbnailUrl(path) !== null) out.push({ key: imageKey(item.id, i), path, title: title ?? fileName(path) })
    })
  }
  for (const item of items) {
    if (item.kind === 'user') own(item, userParts(item, kindOf).pictures)
    else if (item.kind === 'tool') {
      if (!item.images) continue
      const view = toolView(item, false)
      own(item, item.images, [view.verb, view.arg].filter(Boolean).join(' · '))
    } else if (item.kind === 'text') {
      const seen = new Set<string>()
      if (item.text.includes('![')) {
        for (const src of markdownImageSources(item.text)) {
          const path = markdownImagePath(src, cwd)
          if (!path || seen.has(path)) continue
          seen.add(path)
          out.push({ key: markdownImageKey(item.id, path), path, title: src })
        }
      }
      own(item, item.images ?? [])
    }
  }
  return out
}
