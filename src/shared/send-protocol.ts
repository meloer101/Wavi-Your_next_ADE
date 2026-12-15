// How composer text gets into an agent's TUI. See docs/PRD.md §6.9.
// Evidence for every constant below: PRD §6.9 (Claude Code 2.1.296, Codex 0.142.5).
// Pure and synchronous: this file only decides WHAT to write; send-executor.ts performs it.

import { claudeOrCodex, type ClaudeOrCodex } from './agents'
import { defineMessages, pick } from './i18n'
import { resumeScreen } from './limit-resume'
import type { AgentKind } from './types'

const M = defineMessages({
  zh: { confirmDialog: '终端里有确认框，请先在终端中处理', choiceMenu: '终端里有选择框，请先在终端中处理' },
  en: { confirmDialog: 'The terminal shows a confirmation; handle it there first', choiceMenu: 'The terminal shows a choice; handle it there first' }
})

export type SendStep =
  /** Raw bytes to the PTY. */
  | { type: 'write'; data: string }
  /**
   * Block until any needle is visible in the terminal buffer, or fail after timeoutMs.
   * "Visible" means: the number of occurrences of some needle in `SendIo.readScreen()` is higher than it
   * was when the plan started (so stale copies of the same text in the scrollback do not count).
   */
  | { type: 'waitForText'; needles: string[]; timeoutMs: number }
  | { type: 'delay'; ms: number }

/** Planner signature: pure, unit-testable. */
export type PlanSend = (text: string, agent: AgentKind) => SendStep[]

/** What the executor needs from a live session. */
export interface SendIo {
  write(data: string): void
  /** Visible screen text (and recent scrollback) of the session's terminal. */
  readScreen(): string
}

// ---------------------------------------------------------------------------------------------
// Constants (measured, see the spike doc)
// ---------------------------------------------------------------------------------------------

export const PASTE_START = '\x1b[200~'
export const PASTE_END = '\x1b[201~'

/** Per-agent facts about how the TUI composer reacts to pasted text. */
export interface AgentSendProfile {
  /** A paste with MORE chars (UTF-16 length) than this collapses into a placeholder. */
  placeholderOverChars: number
  /** A paste with at least this many `\n` collapses into a placeholder (null = line count is irrelevant). */
  placeholderAtNewlines: number | null
  /** Text of the placeholder, e.g. `[Pasted text #3 +4 lines]` starts with this (null: none known). */
  placeholderNeedle: string | null
  /** Wait between "paste is visible" and the submitting `\r`. */
  preEnterDelayMs: number
}

export const AGENT_PROFILES: Record<ClaudeOrCodex, AgentSendProfile> = {
  // Claude Code 2.1.296: >800 chars or >=3 newlines -> `[Pasted text #N]` / `[Pasted text #N +K lines]`.
  // A placeholder paste reaches the model wrapped in `<pasted_content id="…">…</pasted_content id="…">`.
  claude: { placeholderOverChars: 800, placeholderAtNewlines: 3, placeholderNeedle: '[Pasted text', preEnterDelayMs: 60 },
  // Codex 0.142.5: >1000 chars -> `[Pasted Content N chars]`; the model gets the text verbatim.
  // 0 ms already worked with bracketed paste; 150 ms is cheap insurance against its 120 ms paste-burst window.
  codex: { placeholderOverChars: 1000, placeholderAtNewlines: null, placeholderNeedle: '[Pasted Content', preEnterDelayMs: 150 }
}

/**
 * The other CLIs are not measured: no placeholder is assumed (the echo of the first line proves the paste arrived)
 * and Enter waits as long as Codex's, which covers the paste-burst windows the Ink / Bubble Tea composers have.
 */
export const GENERIC_SEND_PROFILE: AgentSendProfile = { placeholderOverChars: Number.POSITIVE_INFINITY, placeholderAtNewlines: null, placeholderNeedle: null, preEnterDelayMs: 150 }

/**
 * Read from the other CLIs' sources rather than measured in a terminal. Pi 1.5.2 (pi-tui `Editor.handlePaste`): a
 * paste of more than 10 lines or more than 1000 chars (UTF-16, control chars other than `\n` dropped) becomes
 * `[paste #N +K lines]` / `[paste #N K chars]`, and the model gets the text verbatim.
 */
export const OTHER_AGENT_PROFILES: Partial<Record<Exclude<AgentKind, 'shell' | ClaudeOrCodex>, AgentSendProfile>> = {
  pi: { placeholderOverChars: 1000, placeholderAtNewlines: 10, placeholderNeedle: '[paste #', preEnterDelayMs: 150 }
}

export function sendProfile(agent: Exclude<AgentKind, 'shell'>): AgentSendProfile {
  const own = claudeOrCodex(agent)
  if (own) return AGENT_PROFILES[own]
  return OTHER_AGENT_PROFILES[agent as Exclude<AgentKind, 'shell' | ClaudeOrCodex>] ?? GENERIC_SEND_PROFILE
}

/** Gap between the `/` keystroke and the bracketed paste carrying the rest of a slash command. */
export const SLASH_KEY_GAP_MS = 150

/** "Typed" delivery (no bracketed paste), used for Claude `/cmd` text that would otherwise become a placeholder. */
export const TYPED_CHUNK_CHARS = 100
export const TYPED_CHUNK_GAP_MS = 15
/** Alt+Enter: inserts a newline in Claude Code's composer without submitting. */
export const NEWLINE_KEY = '\x1b\r'

export const SUBMIT_KEY = '\r'

const NEEDLE_MAX_CHARS = 20
const WAIT_BASE_MS = 2000
const WAIT_MS_PER_KB = 25
const WAIT_MAX_MS = 20_000
const SHELL_ENTER_DELAY_MS = 20

// ---------------------------------------------------------------------------------------------
// Helpers (exported for tests and for the composer's UI hints)
// ---------------------------------------------------------------------------------------------

export function utf8ByteLength(text: string): number {
  return new TextEncoder().encode(text).length
}

/**
 * Timeout for "the pasted text shows up in the terminal". Scales with UTF-8 BYTES, not JS string length:
 * CJK is 3 bytes per char, so a char-based budget is 3x too small (Nimbalyst #1387).
 */
export function pasteTimeoutMs(byteLength: number): number {
  return Math.min(WAIT_MAX_MS, WAIT_BASE_MS + Math.ceil((byteLength / 1024) * WAIT_MS_PER_KB))
}

/**
 * Canonical form of composer text before it is sent: LF newlines, and no control characters that could
 * terminate the bracketed paste early or be interpreted by the TUI (ESC, Ctrl+C, …). Tabs and newlines stay.
 */
export function normalizeSendText(text: string): string {
  // eslint-disable-next-line no-control-regex
  return text.replace(/\r\n?/g, '\n').replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '')
}

/** Wrap text in bracketed-paste markers. The text must already be normalized. */
export function bracketedPaste(text: string): string {
  return PASTE_START + text + PASTE_END
}

/**
 * Bytes that put normalized `text` into a shell or TUI input line without submitting it. A program that turned on
 * bracketed paste (`ESC[?2004h`) takes newlines inside the markers as text. One that did not (macOS's bash 3.2, a
 * bare `sh`) would run every line, and show the markers as `00~` / `01~` — so it gets one line instead: newlines and
 * tabs (completion) become spaces, and nothing is submitted.
 */
export function inputLineText(text: string, bracketedPasteMode: boolean): string {
  return bracketedPasteMode ? bracketedPaste(text) : text.replace(/[\n\t]+/g, ' ')
}

function countChar(text: string, ch: string): number {
  let n = 0
  for (const c of text) if (c === ch) n++
  return n
}

/** Will the agent collapse this text into a `[Pasted …]` placeholder when it is pasted? */
export function becomesPlaceholder(text: string, agent: AgentKind): boolean {
  if (agent === 'shell') return false
  const p = sendProfile(agent)
  if (text.length > p.placeholderOverChars) return true
  return p.placeholderAtNewlines !== null && countChar(text, '\n') >= p.placeholderAtNewlines
}

/**
 * A short, whitespace-free-ish prefix of `line` that is guaranteed to sit on one terminal row
 * (the composer never wraps before column ~24). Returns '' when the line has nothing printable.
 */
function linePrefixNeedle(line: string): string {
  const trimmed = line.trimStart()
  const cut = trimmed.search(/\s{2,}|\t/)
  const head = cut >= 0 ? trimmed.slice(0, cut) : trimmed
  return [...head].slice(0, NEEDLE_MAX_CHARS).join('').trimEnd()
}

/** Needles that prove the pasted text arrived: its visible echo and/or the agent's placeholder. */
export function echoNeedles(text: string, agent: AgentKind): string[] {
  const needles: string[] = []
  if (agent !== 'shell') {
    if (!becomesPlaceholder(text, agent)) {
      const firstLine = text.split('\n').find((l) => l.trim() !== '') ?? ''
      const n = linePrefixNeedle(firstLine)
      if (n) needles.push(n)
    }
    const placeholder = sendProfile(agent).placeholderNeedle
    if (placeholder) needles.push(placeholder)
  }
  return needles
}

/** `/word` with nothing after it: an argument-less slash command. */
export function isBareSlashCommand(text: string): boolean {
  return /^\/[^\s/]+$/.test(text)
}

export function isSlashText(text: string): boolean {
  return /^\/[^\s/]/.test(text)
}

// ---------------------------------------------------------------------------------------------
// Planner
// ---------------------------------------------------------------------------------------------

function planShell(text: string): SendStep[] {
  // A plain shell has no placeholder and no echo guarantee: write, give the line editor a moment, press Enter.
  const body = text.includes('\n') ? bracketedPaste(text) : text
  return [
    { type: 'write', data: body },
    { type: 'delay', ms: SHELL_ENTER_DELAY_MS },
    { type: 'write', data: SUBMIT_KEY }
  ]
}

/** Claude `/cmd` text that a paste would turn into a placeholder (which kills command parsing): type it. */
function planTyped(text: string, agent: AgentKind): SendStep[] {
  const steps: SendStep[] = []
  const lines = text.split('\n')
  lines.forEach((line, i) => {
    if (i > 0) steps.push({ type: 'write', data: NEWLINE_KEY }, { type: 'delay', ms: TYPED_CHUNK_GAP_MS })
    const chars = [...line]
    for (let at = 0; at < chars.length; at += TYPED_CHUNK_CHARS) {
      steps.push({ type: 'write', data: chars.slice(at, at + TYPED_CHUNK_CHARS).join('') })
      steps.push({ type: 'delay', ms: TYPED_CHUNK_GAP_MS })
    }
  })
  // Typed text is echoed 1:1, so wait for the start of the LAST line (guaranteed to be at the start of a row).
  const last = linePrefixNeedle(lines[lines.length - 1] ?? '')
  if (last) steps.push({ type: 'waitForText', needles: [last], timeoutMs: pasteTimeoutMs(utf8ByteLength(text)) })
  steps.push({ type: 'delay', ms: AGENT_PROFILES[agent === 'codex' ? 'codex' : 'claude'].preEnterDelayMs })
  steps.push({ type: 'write', data: SUBMIT_KEY })
  return steps
}

/**
 * Decide the byte-level steps that deliver `text` to `agent` and submit it.
 *
 *  1. normalize; nothing to send -> [];
 *  2. shell: plain write + Enter;
 *  3. `/` first char is written as its own keystroke (opens the slash menu), the rest follows as a paste;
 *     an argument-less `/cmd` gets a trailing space (Codex then refuses to fuzzy-run a half-typed name);
 *  4. body goes in as a bracketed paste;
 *  5. closed loop: wait until the echo or the placeholder is on screen (byte-scaled timeout);
 *  6. Enter is a separate write, after the agent's pre-Enter delay.
 *
 * Sending while the agent is busy needs no special plan: both CLIs queue the message.
 */
export const planSend: PlanSend = (rawText, agent) => {
  const text = normalizeSendText(rawText)
  if (text.trim() === '') return []
  if (agent === 'shell') return planShell(text)

  const profile = sendProfile(agent)
  const slash = isSlashText(text)

  // A pasted `/cmd …` that becomes a placeholder is no longer parsed as a command by Claude (it is sent to
  // the model as `<pasted_content>/cmd …`). Typing it is the only way to keep it a command.
  if (agent === 'claude' && slash && becomesPlaceholder(text, agent)) return planTyped(text, agent)

  const body = slash && isBareSlashCommand(text) ? `${text} ` : text
  const needles = echoNeedles(body, agent)
  const timeoutMs = pasteTimeoutMs(utf8ByteLength(body))

  const steps: SendStep[] = []
  if (slash && !becomesPlaceholder(body, agent)) {
    steps.push({ type: 'write', data: '/' }, { type: 'delay', ms: SLASH_KEY_GAP_MS })
    steps.push({ type: 'write', data: bracketedPaste(body.slice(1)) })
  } else {
    steps.push({ type: 'write', data: bracketedPaste(body) })
  }
  steps.push({ type: 'waitForText', needles, timeoutMs })
  steps.push({ type: 'delay', ms: profile.preEnterDelayMs })
  steps.push({ type: 'write', data: SUBMIT_KEY })
  return steps
}

// ---------------------------------------------------------------------------------------------
// Blockers: do not type while a dialog or a menu is on screen
// ---------------------------------------------------------------------------------------------

export type BlockingDialog = 'claude-trust' | 'codex-trust' | 'codex-hooks' | 'codex-update'

/**
 * The first-run dialogs that swallow keystrokes. Match on the rendered screen text. Codex 0.167 asks `Trust this
 * folder?` with `Trust and continue` / `Open restricted` (older ones `Do you trust the contents of this directory?`),
 * and stops on `Hooks need review` (`Trust all and continue` / `Continue without trusting`) when a hook is new or
 * changed: strings of the 0.167 binary.
 */
export function detectBlockingDialog(screen: string): BlockingDialog | null {
  if (screen.includes('Yes, I trust this folder')) return 'claude-trust'
  if (screen.includes('Do you trust the contents of this directory?') || screen.includes('Trust and continue')) return 'codex-trust'
  if (screen.includes('Hooks need review') && screen.includes('Trust all and continue')) return 'codex-hooks'
  if (screen.includes('Update available!') && screen.includes('Skip until next version')) return 'codex-update'
  return null
}

/**
 * Why nothing may be typed into the session now, or null (PRD §2: Wavi never sends anything the user did not ask for).
 * A startup dialog swallows the keys; a menu over the agent's input line — Claude's `/rate-limit-options` or a
 * permission dialog, Codex's switch-model pop-up (`resumeScreen()`) — takes them as a choice: §6.7, 继续 + Enter there
 * switched Codex's model. Only a menu is refused, not a screen without the agent's input line (a shell has none).
 * The menus stay out of `detectBlockingDialog()`: they are not startup states.
 */
export function sendRefusal(agent: AgentKind | undefined, screen: string): string | null {
  if (detectBlockingDialog(screen)) return pick(M).confirmDialog
  const own = claudeOrCodex(agent)
  if (own && resumeScreen(own, screen) === 'dialog') return pick(M).choiceMenu
  return null
}
