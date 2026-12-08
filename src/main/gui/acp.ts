// ACP (Agent Client Protocol) `session/update` notifications and `session/request_permission` → GUI events
// (PRD F23 / §6.17), for the agents that speak ACP (Gemini, Qwen, OpenCode, Goose, Kimi, Kiro, Copilot, Cursor,
// Droid, Cline, Auggie, CodeBuddy, Grok, Antigravity; Pi and Amp through adapters). ACP streams message chunks with
// no "message done" signal: a run of chunks is one block, finished when anything else arrives or the prompt returns.
// Pure: the session host owns the process and the JSON-RPC ids.

import {
  effortLabel,
  permissionOption,
  planOption,
  type GuiAnswer,
  type GuiCommand,
  type GuiConfigOption,
  type GuiEvent,
  type GuiPermission,
  type GuiPermissionOption,
  type GuiPrompt
} from '@shared/gui-chat'
import { CHAT_LIMITS, fileDiffs, keptImages, keptImagesOfContent, lineDiff, rel, todosArg, todosOf, type ChatItem, type FileDiff, type KeepImage } from '@shared/transcript-chat'
import { defineMessages, localized, pick } from '@shared/i18n'

const M = defineMessages({
  zh: { interrupted: '已中断', model: '模型', mode: '模式' },
  en: { interrupted: 'Interrupted', model: 'Model', mode: 'Mode' }
})

const M_OPTIONS = defineMessages<Record<GuiPermissionOption['kind'], string>>({
  zh: { reject_once: '拒绝', reject_always: '总是拒绝', allow_always: '总是允许', allow_once: '允许' },
  en: { reject_once: 'Deny', reject_always: 'Always deny', allow_always: 'Always allow', allow_once: 'Allow' }
})

type Rec = Record<string, unknown>
const isRec = (v: unknown): v is Rec => typeof v === 'object' && v !== null && !Array.isArray(v)
const str = (v: unknown): string | undefined => (typeof v === 'string' ? v : undefined)
const clip = (text: string, max: number): string => (text.length > max ? `${text.slice(0, max)}…` : text)
const tail = (text: string, max: number): string => (text.length > max ? `…${text.slice(text.length - max)}` : text)

type ToolItem = Extract<ChatItem, { kind: 'tool' }>

/** ACP tool kinds → the names the chat view shows (same words as Claude's tools where they match). */
const KIND_NAMES: Record<string, string> = {
  read: 'Read',
  edit: 'Edit',
  delete: 'Delete',
  move: 'Move',
  search: 'Search',
  execute: 'Bash',
  think: 'Think',
  fetch: 'Fetch',
  switch_mode: 'Mode',
  other: 'Tool'
}

function textOfBlock(block: unknown): string {
  return isRec(block) && block.type === 'text' ? (str(block.text) ?? '') : ''
}

/** The diff blocks of a tool call's content, one per file. */
function diffsOfContent(content: unknown, cwd: string): FileDiff[] {
  const diffs = (Array.isArray(content) ? content : []).filter((c): c is Rec => isRec(c) && c.type === 'diff')
  return fileDiffs(diffs.map((d) => ({ path: rel(str(d.path) ?? '', cwd), hunks: lineDiff(str(d.oldText) ?? '', str(d.newText) ?? '') })))
}

function outputOfContent(content: unknown): string | undefined {
  const text = (Array.isArray(content) ? content : [])
    .filter(isRec)
    .map((c) => (c.type === 'content' ? textOfBlock(c.content) : ''))
    .filter(Boolean)
    .join('\n')
  return text ? tail(text, CHAT_LIMITS.output) : undefined
}

/** A shell call's command line, from the protocol's `rawInput` (Cursor and Grok titles wrap it in other words). */
function commandOfRaw(raw: unknown): string | undefined {
  if (!isRec(raw)) return undefined
  if (Array.isArray(raw.command)) {
    const words = raw.command.filter((w): w is string => typeof w === 'string')
    // `['/bin/zsh', '-lc', 'wavi run …']`: the script is the command; joined, its quoting would be lost.
    if (words.length === 3 && /(?:^|\/)(?:ba|z)?sh$/.test(words[0] ?? '') && /^-[a-z]*c$/.test(words[1] ?? '')) return words[2]
    return words.join(' ') || undefined
  }
  return str(raw.command)
}

/** A shell call's output when its content carries none (Cursor: `rawOutput.stdout` only, measured 2026-12-07). */
function outputOfRaw(raw: unknown): string | undefined {
  const text = typeof raw === 'string' ? raw : isRec(raw) ? [str(raw.stdout), str(raw.stderr)].filter(Boolean).join('\n') : ''
  return text.trim() ? tail(text, CHAT_LIMITS.output) : undefined
}

/** The pictures of a tool call's content (`{ type: 'content', content: { type: 'image', data, mimeType } }`), kept as files. */
function imagesOfContent(content: unknown, keep: KeepImage | undefined): string[] | undefined {
  return keptImagesOfContent((Array.isArray(content) ? content : []).filter(isRec).map((c) => (c.type === 'content' ? c.content : undefined)), keep)
}

/**
 * The chat name for an agent that reports every tool as kind `other` (DeepSeek Harness: `write`, `bash`, …), from the
 * tool's own name. Any other title stays `Tool`.
 */
const TOOL_NAMES: ReadonlyArray<readonly [RegExp, string]> = [
  [/^(bash|shell|pwsh)$/, 'Bash'],
  [/^(write|edit|str_replace_editor|apply_patch|fs_patch)$/, 'Edit'],
  [/^(read|view)$/, 'Read'],
  [/^(grep|glob|ls|search|web_search)$/, 'Search'],
  [/^(web_fetch|fetch)$/, 'Fetch']
]
export function toolNameOfTitle(title: string | undefined): string | undefined {
  const lower = title?.trim().toLowerCase()
  return lower ? TOOL_NAMES.find(([pattern]) => pattern.test(lower))?.[1] : undefined
}

/** The file a call names in its `rawInput` when it has no `locations`. */
function pathOfRaw(raw: unknown): string | undefined {
  return isRec(raw) ? (str(raw.file_path) ?? str(raw.path)) : undefined
}

const STATE: Record<string, ToolItem['state']> = { pending: 'running', in_progress: 'running', completed: 'ok', failed: 'error' }

export interface AcpPending {
  options: { optionId: string; kind: string }[]
}

export interface AcpNormalizer {
  update(update: Rec): GuiEvent[]
  /** `session/prompt` returned: the turn is over. `failure`: why it failed (an error, a refusal), shown as a line. */
  promptDone(stopReason: string | undefined, failure?: string): GuiEvent[]
  /** The user's own message, shown at once (ACP does not echo it back). */
  /** `attachments`: the files of the pictures it carries inline (Figma 71A). */
  sent(id: string, text: string, images: number, attachments?: readonly string[]): GuiEvent[]
  request(id: string, params: Rec): GuiEvent[]
  /** A permission request Wavi answered itself (接受编辑, acpAutoAllow): its tool row, no prompt. */
  allowed(params: Rec): GuiEvent[]
  pending(id: string): AcpPending | undefined
  settle(id: string): GuiEvent[]
}

export function createAcpNormalizer(cwd: string, now: () => number = Date.now, keep?: KeepImage): AcpNormalizer {
  const items: ChatItem[] = []
  const indexOf = new Map<string, number>()
  const tools = new Map<string, ToolItem>()
  const waiting = new Map<string, AcpPending>()
  let seq = 0
  let live: { kind: 'text' | 'thinking'; text: string } | null = null
  // The pictures the streamed message carries (`agent_message_chunk` of type image), kept as files.
  let liveImages: string[] = []
  // The plan row of this turn: updates rewrite it; a message from the user starts the next one.
  let planId: string | null = null
  // The replayed user message still being received: its chunks arrive back to back.
  let replayed: { key: string; item: Extract<ChatItem, { kind: 'user' }> } | null = null

  const put = (key: string, item: ChatItem): GuiEvent => {
    let index = indexOf.get(key)
    if (index === undefined) {
      index = items.length
      indexOf.set(key, index)
    }
    items[index] = item
    return { type: 'items', changes: [{ index, item }] }
  }
  /** The streamed block becomes a finished item. */
  const flush = (): GuiEvent[] => {
    if (!live) return []
    const done = live
    live = null
    const id = `${done.kind === 'text' ? 't' : 'k'}${seq++}`
    const text = done.text.trim()
    const images = done.kind === 'text' && liveImages.length > 0 ? liveImages.slice(0, CHAT_LIMITS.images) : undefined
    liveImages = []
    const events: GuiEvent[] = [{ type: 'live', live: null }]
    if (text || images) events.push(put(id, done.kind === 'text' ? { kind: 'text', id, at: now(), text: clip(text, CHAT_LIMITS.text), ...(images ? { images } : {}) } : { kind: 'thinking', id, at: now(), text: clip(text, CHAT_LIMITS.thinking) }))
    return events
  }

  function tool(update: Rec): GuiEvent[] {
    const id = str(update.toolCallId)
    if (!id) return []
    const before = tools.get(id)
    const kind = str(update.kind)
    const title = str(update.title)
    const locations = (Array.isArray(update.locations) ? update.locations : []).filter(isRec)
    const path = str(locations[0]?.path) ?? pathOfRaw(update.rawInput)
    const status = str(update.status)
    const files = 'content' in update ? diffsOfContent(update.content, cwd) : (before?.files ?? (before?.diff ? [before.diff] : []))
    const diff = files[0]
    const explicit = kind && kind !== 'other' ? (KIND_NAMES[kind] ?? 'Tool') : undefined
    const name = explicit ?? toolNameOfTitle(title) ?? before?.name ?? 'Tool'
    // A shell call keeps its command line and output: the chat reads `wavi run` and its answer from them (Figma 68′).
    const shell = name === 'Bash'
    const output = ('content' in update ? outputOfContent(update.content) : before?.output) ?? (shell ? outputOfRaw(update.rawOutput) : undefined)
    const command = shell ? (commandOfRaw(update.rawInput) ?? before?.input) : undefined
    const images = 'content' in update ? imagesOfContent(update.content, keep) : before?.images
    const item: ToolItem = {
      kind: 'tool',
      id,
      at: before?.at ?? now(),
      name,
      arg: clip(((path ? rel(path, cwd) : undefined) ?? title ?? before?.arg ?? '').replace(/\s+/g, ' ').trim(), CHAT_LIMITS.arg),
      state: status ? (STATE[status] ?? 'running') : (before?.state ?? 'running'),
      ...(command ? { input: clip(command, CHAT_LIMITS.input) } : {}),
      ...(output ? { output } : {}),
      ...(diff ? { diff } : {}),
      ...(files.length > 1 ? { files } : {}),
      ...(images ? { images } : {})
    }
    tools.set(id, item)
    return [...flush(), put(id, item)]
  }

  return {
    update(update) {
      if (update.sessionUpdate !== 'user_message_chunk') replayed = null
      switch (update.sessionUpdate) {
        case 'agent_message_chunk':
        case 'agent_thought_chunk': {
          const kind = update.sessionUpdate === 'agent_message_chunk' ? 'text' : 'thinking'
          const piece = textOfBlock(update.content)
          const events = live && live.kind !== kind ? flush() : []
          live = { kind, text: (live?.text ?? '') + piece }
          // A picture chunk (`{ type: 'image', data, mimeType }`): kept as a file, drawn under the message's words.
          const picture = kind === 'text' ? keptImagesOfContent([update.content], keep) : undefined
          if (picture) liveImages = [...liveImages, ...picture]
          return live.text === '' ? events : [...events, { type: 'live', live: { ...live } }]
        }
        case 'user_message_chunk': {
          // Replayed history (session/load); a live session shows the user's message from `sent`.
          planId = null
          const piece = textOfBlock(update.content)
          // A picture chunk (`{type: 'image', data, mimeType}`): counted, and kept as a file to draw (Figma 71A).
          const block = isRec(update.content) && update.content.type === 'image' ? update.content : null
          const image = block && typeof block.data === 'string' && typeof block.mimeType === 'string' ? { mediaType: block.mimeType, data: block.data } : null
          const kept = image ? (keptImages([image], keep) ?? []) : []
          const base = replayed?.item ?? { kind: 'user' as const, id: `u${seq}`, at: now(), text: '', images: 0 }
          const files = [...(base.attachments ?? []), ...kept]
          const item = { ...base, text: clip(base.text + piece, CHAT_LIMITS.text), images: base.images + (block ? 1 : 0), ...(files.length > 0 ? { attachments: files } : {}) }
          if (replayed) {
            replayed = { ...replayed, item }
            return [put(replayed.key, item)]
          }
          const key = `u${seq++}`
          replayed = { key, item }
          return [...flush(), put(key, item)]
        }
        case 'tool_call':
        case 'tool_call_update':
          return tool(update)
        case 'plan': {
          // A task row (the list above the composer shows the latest), rewritten by each update within a turn.
          const todos = todosOf(update.entries)
          planId ??= `plan${seq++}`
          return [...flush(), put(planId, { kind: 'tool', id: planId, at: now(), name: 'Plan', arg: todosArg(todos), state: 'ok', todos })]
        }
        case 'available_commands_update':
          return [{ type: 'commands', commands: acpCommands(update.availableCommands) }]
        default:
          return []
      }
    },
    promptDone(stopReason, failure) {
      replayed = null
      const events = flush()
      if (stopReason === 'cancelled') events.push(put(`s${seq}`, { kind: 'system', id: `s${seq++}`, at: now(), text: pick(M).interrupted }))
      else if (failure) events.push(put(`s${seq}`, { kind: 'system', id: `s${seq++}`, at: now(), text: clip(failure, 300) }))
      for (const id of waiting.keys()) events.push({ type: 'prompt-done', id })
      waiting.clear()
      events.push({ type: 'busy', busy: false })
      return events
    },
    sent(id, text, images, attachments) {
      planId = null
      replayed = null
      const files = attachments && attachments.length > 0 ? { attachments: [...attachments] } : {}
      return [...flush(), put(id, { kind: 'user', id, at: now(), text: clip(text, CHAT_LIMITS.text), images, ...files }), { type: 'busy', busy: true }]
    },
    request(id, params) {
      const known = isRec(params.toolCall) ? tools.get(str(params.toolCall.toolCallId) ?? '') : undefined
      const prompt = acpPermissionPrompt(id, params, known)
      const options = (Array.isArray(params.options) ? params.options : []).filter(isRec).map((o) => ({ optionId: str(o.optionId) ?? '', kind: str(o.kind) ?? '' }))
      waiting.set(id, { options })
      const toolCall = isRec(params.toolCall) ? params.toolCall : undefined
      return [...flush(), ...(toolCall ? tool(toolCall) : []), { type: 'prompt', prompt }]
    },
    allowed(params) {
      return [...flush(), ...(isRec(params.toolCall) ? tool(params.toolCall) : [])]
    },
    pending: (id) => waiting.get(id),
    settle(id) {
      return waiting.delete(id) ? [{ type: 'prompt-done', id }] : []
    }
  }
}

const OPTION_ORDER: GuiPermissionOption['kind'][] = ['reject_once', 'reject_always', 'allow_always', 'allow_once']
const OPTION_LABELS = localized(M_OPTIONS)

/**
 * `known`: the tool row an earlier `tool_call` drew for this request's `toolCallId`. An agent whose request carries only
 * the id (DeepSeek Harness) gets its tool and detail from it; a request with its own kind or title keeps them.
 */
export function acpPermissionPrompt(id: string, params: Rec, known?: ToolItem): GuiPrompt {
  const toolCall = isRec(params.toolCall) ? params.toolCall : {}
  const options = (Array.isArray(params.options) ? params.options : [])
    .filter(isRec)
    .flatMap((o): GuiPermissionOption[] => {
      const kind = str(o.kind) as GuiPermissionOption['kind'] | undefined
      const optionId = str(o.optionId)
      return kind && optionId && kind in OPTION_LABELS ? [{ id: optionId, label: OPTION_LABELS[kind], kind }] : []
    })
    .sort((x, y) => OPTION_ORDER.indexOf(x.kind) - OPTION_ORDER.indexOf(y.kind))
  const kind = str(toolCall.kind)
  const title = str(toolCall.title)
  if (known && !kind && !title) return { kind: 'permission', id, tool: known.name, detail: (known.name === 'Bash' ? known.input : undefined) ?? known.arg, options }
  return { kind: 'permission', id, tool: kind ? (KIND_NAMES[kind] ?? 'Tool') : 'Tool', detail: title ?? '', options }
}

/** The `session/request_permission` result for an answer. */
export function acpAnswerResult(pending: AcpPending, answer: GuiAnswer): Rec {
  if (answer.kind === 'permission' && pending.options.some((o) => o.optionId === answer.optionId)) {
    return { outcome: { outcome: 'selected', optionId: answer.optionId } }
  }
  return { outcome: { outcome: 'cancelled' } }
}

export function acpCommands(raw: unknown): GuiCommand[] {
  return (Array.isArray(raw) ? raw : []).filter(isRec).flatMap((c) => {
    const name = str(c.name)
    if (!name) return []
    const hint = isRec(c.input) ? str(c.input.hint) : undefined
    return [{ name, description: str(c.description) ?? '', ...(hint ? { argumentHint: hint } : {}), kind: 'command' as const }]
  })
}

/** Option ids that are reasoning effort when the agent does not mark them `thought_level` (as T3 Code reads them). */
const EFFORT_IDS: ReadonlySet<string> = new Set(['effort', 'reasoning_effort', 'reasoningeffort', 'reasoning', 'thinking', 'thought_level'])

/** A select's values; a grouped list (`{ group, name, options }`) comes flat, its groups' order kept. */
function selectValues(raw: unknown): { value: string; label: string }[] {
  return (Array.isArray(raw) ? raw : []).filter(isRec).flatMap((v) => {
    if (Array.isArray(v.options)) return selectValues(v.options)
    const value = str(v.value) ?? str(v.id)
    return value ? [{ value, label: str(v.name) ?? str(v.label) ?? value }] : []
  })
}

/** `configOptions` from `session/new` (or `config_option_update`) → pickers; falls back to the older modes / models. */
export function acpConfig(session: Rec): GuiConfigOption[] {
  const options = (Array.isArray(session.configOptions) ? session.configOptions : []).filter(isRec)
  if (options.length > 0) {
    return options.flatMap((o): GuiConfigOption[] => {
      const id = str(o.id)
      if (!id || o.type !== 'select') return []
      const effort = o.category === 'thought_level' || EFFORT_IDS.has(id.toLowerCase())
      const category = effort ? 'thought_level' : ((['model', 'mode'] as const).find((c) => c === o.category) ?? 'other')
      const values = selectValues(o.options).map((v) => (effort ? { value: v.value, label: effortLabel(v.value, v.label) } : v))
      return [{ id, category, label: str(o.name) ?? id, current: str(o.currentValue) ?? values[0]?.value ?? '', values }]
    })
  }
  const config: GuiConfigOption[] = []
  if (isRec(session.models)) {
    const values = (Array.isArray(session.models.availableModels) ? session.models.availableModels : []).filter(isRec).flatMap((m) => {
      const value = str(m.modelId)
      return value ? [{ value, label: str(m.name) ?? value }] : []
    })
    config.push({ id: 'model', category: 'model', label: pick(M).model, current: str(session.models.currentModelId) ?? values[0]?.value ?? '', values })
  }
  if (isRec(session.modes)) {
    const values = (Array.isArray(session.modes.availableModes) ? session.modes.availableModes : []).filter(isRec).flatMap((m) => {
      const value = str(m.id)
      return value ? [{ value, label: str(m.name) ?? value }] : []
    })
    config.push({ id: 'mode', category: 'mode', label: pick(M).mode, current: str(session.modes.currentModeId) ?? values[0]?.value ?? '', values })
  }
  return config
}

/** An agent mode that is planning (`plan`, `architect`, or a namespaced one ending so): it becomes the 计划 switch. */
const PLAN_MODE = /(^|[#/:.])(plan|architect)$/i
export const acpPlanValue = (mode: GuiConfigOption | undefined): string | undefined => mode?.values.find((v) => PLAN_MODE.test(v.value))?.value

/** What the ACP driver keeps for Wavi's own pickers (Figma 56). */
export interface AcpPickerState {
  /** The levels this agent gets: 询问, 接受编辑 and 完全访问 (Wavi answers its requests), 自动 only where the agent has its own. */
  levels: readonly GuiPermission[]
  permission: GuiPermission
  /** 计划 when it is a launch argument (AGENT_GUI launchPermission); undefined when it is the agent's own plan mode. */
  launchPlan?: boolean
  /** The agent mode 计划 off returns to. */
  modeBefore?: string
}

/**
 * The pickers as shown (Figma 56): the agent's own, its plan mode taken out of its mode list into 计划 (a mode list
 * with one entry left is not shown), then 权限 and 计划.
 */
export function acpPickers(agent: readonly GuiConfigOption[], state: AcpPickerState): GuiConfigOption[] {
  const mode = agent.find((o) => o.category === 'mode')
  const planValue = acpPlanValue(mode)
  const shown = agent.flatMap((o): GuiConfigOption[] => {
    if (o !== mode || !planValue) return [o]
    const rest = o.values.filter((v) => v.value !== planValue)
    if (rest.length < 2) return []
    const before = state.modeBefore && rest.some((v) => v.value === state.modeBefore) ? state.modeBefore : rest[0]!.value
    return [{ ...o, current: o.current === planValue ? before : o.current, values: rest }]
  })
  shown.push(permissionOption(state.levels, state.permission))
  const plan = state.launchPlan ?? (planValue ? mode!.current === planValue : undefined)
  if (plan !== undefined) shown.push(planOption(plan))
  return shown
}

/** ACP tool kinds that change files: 接受编辑 lets them through without asking. */
const EDIT_KINDS: ReadonlySet<string> = new Set(['edit', 'delete', 'move'])

/**
 * Figma 56: under 接受编辑, Wavi answers a request to change files itself, and under 完全访问 every request (PRD v1.205,
 * as Orca's Full access does) — the option to allow it once (or always, when the agent offers no once). Null: the user
 * is asked.
 */
export function acpAutoAllow(params: Rec, permission: GuiPermission): string | null {
  if (permission !== 'accept-edits' && permission !== 'full-access') return null
  const kind = isRec(params.toolCall) ? str(params.toolCall.kind) : undefined
  if (permission === 'accept-edits' && (!kind || !EDIT_KINDS.has(kind))) return null
  const options = (Array.isArray(params.options) ? params.options : []).filter(isRec)
  const pick = options.find((o) => o.kind === 'allow_once') ?? options.find((o) => o.kind === 'allow_always')
  return pick ? (str(pick.optionId) ?? null) : null
}

/** The request that applies a picker change: `session/set_config_option` when the agent sent configOptions. */
export function acpConfigRequest(sessionId: string, option: GuiConfigOption, value: string, viaConfigOptions: boolean): { method: string; params: Rec } {
  if (viaConfigOptions) return { method: 'session/set_config_option', params: { sessionId, configId: option.id, value } }
  if (option.category === 'mode') return { method: 'session/set_mode', params: { sessionId, modeId: value } }
  return { method: 'session/set_model', params: { sessionId, modelId: value } }
}
