// User settings (PRD §4 F7). Persisted by main in <userData>/settings.json; every window receives
// changes through TrApi.settings.onChange. Pure: sanitizing never throws, unknown/invalid values
// fall back to defaults so a hand-edited file can't break the app.
import { headlessAgent, type HeadlessAgent } from './agents'
import { isLanguagePreference, type LanguagePreference } from './i18n'
import { DEFAULT_PORT_BASE, PORT_BASE_LIMITS } from './ports'
import { DEFAULT_REMOTE_PORT } from './remote'

export type ThemePreference = 'system' | 'dark' | 'light'

/** 对话宽度 (PRD F23 v1.127, Figma 51): the chat column's width; `full` fills the card. */
export const CHAT_WIDTHS = ['narrow', 'medium', 'wide', 'full'] as const
export type ChatWidth = (typeof CHAT_WIDTHS)[number]
export const CHAT_WEIGHTS = [300, 400, 500] as const
export type ChatWeight = (typeof CHAT_WEIGHTS)[number]

/** 设置 · 外观 · 对话 (PRD F23 v1.127; v1.263): how GUI sessions read. Their text is in the interface font. */
export interface ChatAppearance {
  width: ChatWidth
  fontWeight: ChatWeight
  /** px */
  fontSize: number
}

/**
 * 设置 · 外观 (PRD v1.263, v1.266): one light and one dark palette in an opaque window. What is left to choose is the
 * language, the theme, the terminal's type, the chat's size, weight and width, and screen reader mode.
 */
export interface AppearanceSettings {
  /** 语言 · 界面语言 (Figma 89): 跟随系统 resolves in main from the system's preferred languages (shared/i18n.ts). */
  language: LanguagePreference
  /** `system` follows macOS; `light` / `dark` stay fixed. */
  theme: ThemePreference
  /** Latin monospace family for the terminal. */
  latinFont: string
  /** CJK family placed right after latinFont in the stack. */
  cjkFont: string
  /** Terminal font size, px. */
  fontSize: number
  /** Terminal line height as a multiple of fontSize (xterm semantics). */
  lineHeight: number
  ligatures: boolean
  /** Terminal screen reader mode (VoiceOver reads the output). */
  screenReader: boolean
  /** GUI sessions (Figma 123D). */
  chat: ChatAppearance
}

/** TR_PORT blocks (PRD F4 · 脚本与端口): worktree n gets `base + 10n` … `+ 9`. */
export interface PortSettings {
  base: number
}

/** 设置 · Worktree · 归档 (PRD F15). */
export interface ArchiveSettings {
  /** Archive the worktree once its merge chain reaches 归档: its PR merged or closed on GitHub, or a local 合并 pushed
   *  with the base and that push's CI settled (pull-requests/auto-archive.ts). Off by default. */
  afterMerge: boolean
}

/** 设置 · 额度 · 提醒 (PRD F11, Figma 18D). On by default: it only notifies. */
export interface AlertSettings {
  /** A plan window crossed 75 % / 90 % / used up: one system notification each, per period. */
  usage: boolean
}

/** 设置 · 自动化 · PR (PRD F16 v1.63). */
export interface PrSettings {
  /** 创建 PR 面板 ends the body with this turn's checks and Wavi's review. On by default; the user can delete it there. */
  evidence: boolean
  /**
   * Which CLI writes the commit message and the PR title / body (PRD F16 v1.257), on the user's own login, in a separate
   * headless run: `auto` is the session's agent when it is Claude or Codex, else the installed Claude, else Codex;
   * or always one of the two. The old value `session` reads as `auto`.
   */
  writer: 'auto' | HeadlessAgent
  /** Model for Claude's runs; empty uses the CLI's own. Haiku by default: a commit message needs no big model. */
  writerClaudeModel: string
  /** Model for Codex's runs; empty uses the CLI's own (at low reasoning effort). */
  writerCodexModel: string
  /** Opening the sheet runs AI 写 at once. Off by default: it spends the user's quota. */
  writeOnOpen: boolean
}

/**
 * 设置 · 自动化 · 派活 (PRD F21 v1.66). An agent may start new sessions through Wavi's tools; each batch waits for the
 * user's 开始 unless `autoApprove` is on (off by default: it spends the user's quota).
 */
export interface DispatchSettings {
  /** Agents get Wavi's dispatch tools (takes effect for agents started from now on). */
  tools: boolean
  /** Start the sessions an agent asks for without the confirmation strip (the limits still apply). */
  autoApprove: boolean
  /** 「leader 会话」(PRD F21 v1.198): the new-session panel offers 作为 leader. Off by default. */
  leader: boolean
}

/** 设置 · 自动化 · 定时任务 (PRD F24). */
export interface ScheduleSettings {
  /** 全部暂停: nothing runs or catches up; on again, every task starts from its next time. */
  paused: boolean
  /** Wavi 关着时也运行: after ⌘Q the pty daemon opens Wavi in the background when a task is due. */
  whileClosed: boolean
  /** 登录时在后台打开 Wavi (a macOS login item). */
  openAtLogin: boolean
  /** 让 agent 建定时任务: `wavi schedule`, each one confirmed by the user. */
  agents: boolean
}

/** 设置 · 手机 (PRD F22). Off until the user turns it on: while on, Wavi listens on `port` for paired phones. */
export interface RemoteSettings {
  enabled: boolean
  port: number
  /** Push 等你处理 / 做完 / 出错 to the paired phones. */
  push: boolean
}

/** 设置 · 自动化 · 电源 (PRD v1.238): keep the Mac from idle-sleeping while Wavi runs. */
export interface PowerSettings {
  keepAwake: boolean
}

export interface AppSettings {
  version: 1
  appearance: AppearanceSettings
  ports: PortSettings
  archive: ArchiveSettings
  alerts: AlertSettings
  pr: PrSettings
  dispatch: DispatchSettings
  remote: RemoteSettings
  schedules: ScheduleSettings
  power: PowerSettings
}

/** An appearance patch; its nested object (chat) merges one level deeper. */
export type AppearancePatch = Partial<Omit<AppearanceSettings, 'chat'>> & {
  chat?: Partial<ChatAppearance>
}

export interface SettingsPatch {
  appearance?: AppearancePatch
  ports?: Partial<PortSettings>
  archive?: Partial<ArchiveSettings>
  alerts?: Partial<AlertSettings>
  pr?: Partial<PrSettings>
  dispatch?: Partial<DispatchSettings>
  remote?: Partial<RemoteSettings>
  schedules?: Partial<ScheduleSettings>
  power?: Partial<PowerSettings>
}

export const DEFAULT_SETTINGS: AppSettings = {
  version: 1,
  appearance: {
    language: 'system',
    theme: 'system',
    latinFont: 'JetBrains Mono Variable',
    cjkFont: 'PingFang SC',
    fontSize: 13,
    // xterm multiplies the font's own line height: 1 is what a normal terminal shows. Taller rows stretch
    // block-drawn art such as the Claude Code logo.
    lineHeight: 1,
    ligatures: false,
    screenReader: false,
    chat: { width: 'narrow', fontWeight: 400, fontSize: 14 }
  },
  ports: { base: DEFAULT_PORT_BASE },
  archive: { afterMerge: false },
  alerts: { usage: true },
  pr: {
    evidence: true,
    writer: 'auto',
    writerClaudeModel: 'haiku',
    writerCodexModel: '',
    writeOnOpen: false
  },
  dispatch: { tools: true, autoApprove: false, leader: false },
  remote: { enabled: false, port: DEFAULT_REMOTE_PORT, push: true },
  schedules: { paused: false, whileClosed: true, openAtLogin: false, agents: true },
  power: { keepAwake: true }
}

const MODEL_ID = /^[A-Za-z0-9._:@/-]{1,64}$/

export const LIMITS = {
  fontSize: { min: 9, max: 28 },
  lineHeight: { min: 1, max: 2.2 },
  fontName: 120,
  chatFontSize: { min: 12, max: 18 }
} as const

function chat(value: unknown): ChatAppearance {
  const d = DEFAULT_SETTINGS.appearance.chat
  const v = typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {}
  return {
    width: (CHAT_WIDTHS as readonly unknown[]).includes(v.width) ? (v.width as ChatWidth) : d.width,
    fontWeight: (CHAT_WEIGHTS as readonly unknown[]).includes(v.fontWeight) ? (v.fontWeight as ChatWeight) : d.fontWeight,
    fontSize: Math.round(num(v.fontSize, d.fontSize, LIMITS.chatFontSize))
  }
}

function num(value: unknown, fallback: number, range: { min: number; max: number }): number {
  if (typeof value !== 'number' || !Number.isFinite(value)) return fallback
  return Math.min(range.max, Math.max(range.min, value))
}

function str(value: unknown, fallback: string, max: number): string {
  if (typeof value !== 'string') return fallback
  const trimmed = value.trim()
  return trimmed === '' || trimmed.length > max ? fallback : trimmed
}

function appearance(value: unknown): AppearanceSettings {
  const d = DEFAULT_SETTINGS.appearance
  const v = typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {}
  return {
    language: isLanguagePreference(v.language) ? v.language : d.language,
    theme: v.theme === 'dark' || v.theme === 'light' || v.theme === 'system' ? v.theme : d.theme,
    latinFont: str(v.latinFont, d.latinFont, LIMITS.fontName),
    cjkFont: str(v.cjkFont, d.cjkFont, LIMITS.fontName),
    fontSize: Math.round(num(v.fontSize, d.fontSize, LIMITS.fontSize)),
    lineHeight: Math.round(num(v.lineHeight, d.lineHeight, LIMITS.lineHeight) * 100) / 100,
    ligatures: typeof v.ligatures === 'boolean' ? v.ligatures : d.ligatures,
    screenReader: typeof v.screenReader === 'boolean' ? v.screenReader : d.screenReader,
    chat: chat(v.chat)
  }
}

function ports(value: unknown): PortSettings {
  const v = typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {}
  return {
    base: Math.round(num(v.base, DEFAULT_PORT_BASE, PORT_BASE_LIMITS))
  }
}

/** Any JSON value → valid settings. */
export function sanitizeSettings(raw: unknown): AppSettings {
  const v = typeof raw === 'object' && raw !== null ? (raw as Record<string, unknown>) : {}
  const a = typeof v.archive === 'object' && v.archive !== null ? (v.archive as Record<string, unknown>) : {}
  const al = typeof v.alerts === 'object' && v.alerts !== null ? (v.alerts as Record<string, unknown>) : {}
  const dp = typeof v.dispatch === 'object' && v.dispatch !== null ? (v.dispatch as Record<string, unknown>) : {}
  const rm = typeof v.remote === 'object' && v.remote !== null ? (v.remote as Record<string, unknown>) : {}
  const sc = typeof v.schedules === 'object' && v.schedules !== null ? (v.schedules as Record<string, unknown>) : {}
  const sd = DEFAULT_SETTINGS.schedules
  const pw = typeof v.power === 'object' && v.power !== null ? (v.power as Record<string, unknown>) : {}
  return {
    version: 1,
    appearance: appearance(v.appearance),
    ports: ports(v.ports),
    archive: { afterMerge: typeof a.afterMerge === 'boolean' ? a.afterMerge : DEFAULT_SETTINGS.archive.afterMerge },
    alerts: { usage: typeof al.usage === 'boolean' ? al.usage : DEFAULT_SETTINGS.alerts.usage },
    pr: prSettings(v.pr),
    dispatch: {
      tools: typeof dp.tools === 'boolean' ? dp.tools : DEFAULT_SETTINGS.dispatch.tools,
      autoApprove: typeof dp.autoApprove === 'boolean' ? dp.autoApprove : DEFAULT_SETTINGS.dispatch.autoApprove,
      leader: typeof dp.leader === 'boolean' ? dp.leader : DEFAULT_SETTINGS.dispatch.leader
    },
    remote: {
      enabled: typeof rm.enabled === 'boolean' ? rm.enabled : DEFAULT_SETTINGS.remote.enabled,
      port: typeof rm.port === 'number' && Number.isInteger(rm.port) && rm.port >= 1024 && rm.port <= 65535 ? rm.port : DEFAULT_SETTINGS.remote.port,
      push: typeof rm.push === 'boolean' ? rm.push : DEFAULT_SETTINGS.remote.push
    },
    schedules: {
      paused: typeof sc.paused === 'boolean' ? sc.paused : sd.paused,
      whileClosed: typeof sc.whileClosed === 'boolean' ? sc.whileClosed : sd.whileClosed,
      openAtLogin: typeof sc.openAtLogin === 'boolean' ? sc.openAtLogin : sd.openAtLogin,
      agents: typeof sc.agents === 'boolean' ? sc.agents : sd.agents
    },
    power: { keepAwake: typeof pw.keepAwake === 'boolean' ? pw.keepAwake : DEFAULT_SETTINGS.power.keepAwake }
  }
}

function prSettings(value: unknown): PrSettings {
  const d = DEFAULT_SETTINGS.pr
  const v = typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {}
  return {
    evidence: typeof v.evidence === 'boolean' ? v.evidence : d.evidence,
    writer: headlessAgent(v.writer) ?? d.writer,
    writerClaudeModel: typeof v.writerClaudeModel === 'string' && (v.writerClaudeModel === '' || MODEL_ID.test(v.writerClaudeModel)) ? v.writerClaudeModel : d.writerClaudeModel,
    writerCodexModel: typeof v.writerCodexModel === 'string' && (v.writerCodexModel === '' || MODEL_ID.test(v.writerCodexModel)) ? v.writerCodexModel : d.writerCodexModel,
    writeOnOpen: typeof v.writeOnOpen === 'boolean' ? v.writeOnOpen : d.writeOnOpen
  }
}

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null

function mergeAppearance(current: AppearanceSettings, patch: Record<string, unknown>): Record<string, unknown> {
  return {
    ...current,
    ...patch,
    chat: isRecord(patch.chat) ? { ...current.chat, ...patch.chat } : current.chat
  }
}

/** Applies a (possibly untrusted) patch and re-sanitizes the result. */
export function applySettingsPatch(current: AppSettings, patch: unknown): AppSettings {
  const p = typeof patch === 'object' && patch !== null ? (patch as Record<string, unknown>) : {}
  const nextAppearance = typeof p.appearance === 'object' && p.appearance !== null ? mergeAppearance(current.appearance, p.appearance as Record<string, unknown>) : current.appearance
  const nextPorts = typeof p.ports === 'object' && p.ports !== null ? { ...current.ports, ...(p.ports as object) } : current.ports
  const nextArchive = typeof p.archive === 'object' && p.archive !== null ? { ...current.archive, ...(p.archive as object) } : current.archive
  const nextAlerts = typeof p.alerts === 'object' && p.alerts !== null ? { ...current.alerts, ...(p.alerts as object) } : current.alerts
  const nextPr = typeof p.pr === 'object' && p.pr !== null ? { ...current.pr, ...(p.pr as object) } : current.pr
  const nextDispatch = typeof p.dispatch === 'object' && p.dispatch !== null ? { ...current.dispatch, ...(p.dispatch as object) } : current.dispatch
  const nextRemote = typeof p.remote === 'object' && p.remote !== null ? { ...current.remote, ...(p.remote as object) } : current.remote
  const nextSchedules = typeof p.schedules === 'object' && p.schedules !== null ? { ...current.schedules, ...(p.schedules as object) } : current.schedules
  const nextPower = typeof p.power === 'object' && p.power !== null ? { ...current.power, ...(p.power as object) } : current.power
  return sanitizeSettings({
    ...current,
    appearance: nextAppearance,
    ports: nextPorts,
    archive: nextArchive,
    alerts: nextAlerts,
    pr: nextPr,
    dispatch: nextDispatch,
    remote: nextRemote,
    schedules: nextSchedules,
    power: nextPower
  })
}
