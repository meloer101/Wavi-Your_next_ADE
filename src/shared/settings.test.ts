import { describe, expect, it } from 'vitest'
import { applySettingsPatch, DEFAULT_SETTINGS, sanitizeSettings } from './settings'

describe('sanitizeSettings', () => {
  it('returns defaults for garbage', () => {
    expect(sanitizeSettings(null)).toEqual(DEFAULT_SETTINGS)
    expect(sanitizeSettings('nope')).toEqual(DEFAULT_SETTINGS)
    expect(sanitizeSettings({ appearance: 42 })).toEqual(DEFAULT_SETTINGS)
  })

  it('clamps numbers and rejects bad values field by field', () => {
    const s = sanitizeSettings({
      appearance: { fontSize: 100, lineHeight: 0.2, latinFont: '  Menlo ', ligatures: 'yes' }
    })
    expect(s.appearance.fontSize).toBe(28)
    expect(s.appearance.lineHeight).toBe(1)
    expect(s.appearance.latinFont).toBe('Menlo')
    expect(s.appearance.ligatures).toBe(false)
  })

  it('drops the old gradient / image background: the terminal follows the theme (v1.2)', () => {
    const s = sanitizeSettings({ appearance: { background: { kind: 'gradient', from: '#1f1f1f', to: '#050505', angle: 160 }, fontSize: 14 } })
    expect(s.appearance).not.toHaveProperty('background')
    expect(s.appearance.fontSize).toBe(14)
  })
})

describe('one appearance (PRD v1.263)', () => {
  /** What v1.262 saved: a theme, a material, a picture, an imported palette, opacities and the chat's own fonts. */
  const saved = {
    version: 1,
    appearance: {
      language: 'zh',
      theme: 'dark',
      fullscreenBackdrop: 'dune',
      latinFont: 'Menlo',
      cjkFont: 'PingFang SC',
      fontSize: 15,
      lineHeight: 1.1,
      ligatures: true,
      terminalBackground: { mode: 'custom', color: '#262427' },
      terminalColors: { foreground: '#fcfcfa', cursor: '#fcfcfa', selection: '#5c5b5d', ansi: Array.from({ length: 16 }, () => '#123456') },
      terminalOpacity: 0.6,
      screenReader: true,
      chat: { width: 'wide', latinFont: 'Inter', cjkFont: 'Songti SC', fontWeight: 500, fontSize: 16, opacity: 0.5, avatar: 'data:image/png;base64,AAAA' },
      windowMaterial: 'glass',
      backgroundImage: `${'0f'.repeat(32)}.jpg`,
      backgroundBlur: 0.4
    }
  }

  it('reads a v1.262 file, keeps the theme and chat weight (v1.267) and drops the retired keys', () => {
    expect(sanitizeSettings(saved).appearance).toStrictEqual({
      language: 'zh',
      theme: 'dark',
      latinFont: 'Menlo',
      cjkFont: 'PingFang SC',
      fontSize: 15,
      lineHeight: 1.1,
      ligatures: true,
      screenReader: true,
      chat: { width: 'wide', fontWeight: 500, fontSize: 16 }
    })
  })

  it('does not take them back from a patch either', () => {
    const patch = { appearance: { windowMaterial: 'solid', chat: { opacity: 0.5 } } }
    expect(applySettingsPatch(DEFAULT_SETTINGS, patch)).toStrictEqual(DEFAULT_SETTINGS)
  })
})

describe('theme and chat weight (PRD v1.267)', () => {
  it('follows the system at weight 400 by default', () => {
    expect(DEFAULT_SETTINGS.appearance.theme).toBe('system')
    expect(DEFAULT_SETTINGS.appearance.chat.fontWeight).toBe(400)
  })

  it('takes each offered value and falls back to the default for anything else', () => {
    for (const theme of ['system', 'light', 'dark']) expect(sanitizeSettings({ appearance: { theme } }).appearance.theme).toBe(theme)
    for (const fontWeight of [300, 400, 500]) expect(sanitizeSettings({ appearance: { chat: { fontWeight } } }).appearance.chat.fontWeight).toBe(fontWeight)
    for (const theme of ['sepia', '', 1, null]) expect(sanitizeSettings({ appearance: { theme } }).appearance.theme).toBe('system')
    for (const fontWeight of [600, '500', 450, null]) expect(sanitizeSettings({ appearance: { chat: { fontWeight } } }).appearance.chat.fontWeight).toBe(400)
  })
})

describe('applySettingsPatch', () => {
  it('merges appearance fields and keeps the rest', () => {
    const next = applySettingsPatch(DEFAULT_SETTINGS, { appearance: { cjkFont: 'Noto Sans SC', fontSize: 14 } })
    expect(next.appearance.cjkFont).toBe('Noto Sans SC')
    expect(next.appearance.fontSize).toBe(14)
    expect(next.appearance.latinFont).toBe(DEFAULT_SETTINGS.appearance.latinFont)
  })

  it('keeps the TR_PORT base whole and in range (PRD F4)', () => {
    expect(DEFAULT_SETTINGS.ports.base).toBe(41000)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { ports: { base: 50000 } }).ports.base).toBe(50000)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { ports: { base: 80 } }).ports.base).toBe(1024)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { ports: { base: 'x' } }).ports.base).toBe(41000)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { appearance: { fontSize: 14 } }).ports).toEqual(DEFAULT_SETTINGS.ports)
  })

  it('ignores junk patches', () => {
    expect(applySettingsPatch(DEFAULT_SETTINGS, 'x')).toEqual(DEFAULT_SETTINGS)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { appearance: { fontSize: 'big' } })).toEqual(DEFAULT_SETTINGS)
  })

  it('reads a file with the 代码审阅 settings older builds saved, and drops them (PRD v1.261)', () => {
    const old = { review: { beforePush: true, afterTurnWithCommits: true, mode: 'agent-command', model: 'haiku' } }
    const settings = sanitizeSettings(old)
    expect(settings).toEqual(DEFAULT_SETTINGS)
    expect(settings).not.toHaveProperty('review')
  })
})

describe('archive settings (F15)', () => {
  it('starts with 合并后自动归档 off and takes a boolean patch only', () => {
    expect(DEFAULT_SETTINGS.archive.afterMerge).toBe(false)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { archive: { afterMerge: true } }).archive.afterMerge).toBe(true)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { archive: { afterMerge: 'yes' } }).archive.afterMerge).toBe(false)
    expect(sanitizeSettings({}).archive).toEqual({ afterMerge: false })
  })
})

describe('设置 · Worktree · 端口 (PRD F17 v1.207: 自动打开 is gone)', () => {
  it('drops the retired autoOpen switch a saved file still has', () => {
    expect(sanitizeSettings({ ports: { base: 42000, autoOpen: true } }).ports).toEqual({ base: 42000 })
  })
})

describe('alert settings (F11 · 额度提醒)', () => {
  it('turns usage alerts on by default and keeps only booleans', () => {
    expect(DEFAULT_SETTINGS.alerts.usage).toBe(true)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { alerts: { usage: false } }).alerts.usage).toBe(false)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { alerts: { usage: 'no' } }).alerts.usage).toBe(true)
    expect(sanitizeSettings({}).alerts).toEqual({ usage: true })
  })
})

describe('设置 · 自动化 · PR (PRD F16 v1.63)', () => {
  it('starts with the evidence block on', () => {
    expect(DEFAULT_SETTINGS.pr).toEqual({
      evidence: true,
      writer: 'auto',
      writerClaudeModel: 'haiku',
      writerCodexModel: '',
      writeOnOpen: false
    })
  })

  it('AI 写 (v1.68): the session\'s agent on Haiku by default, never writing on open unless asked, and only model names', () => {
    const pr = applySettingsPatch(DEFAULT_SETTINGS, { pr: { writer: 'codex', writerCodexModel: 'gpt-5-mini', writerClaudeModel: 'rm -rf /', writeOnOpen: true } }).pr
    expect(pr).toMatchObject({ writer: 'codex', writerCodexModel: 'gpt-5-mini', writerClaudeModel: 'haiku', writeOnOpen: true })
    expect(sanitizeSettings({ pr: { writer: 'gemini' } }).pr.writer).toBe('auto')
    // An old file's 「会话里的 agent」 reads as the default.
    expect(sanitizeSettings({ pr: { writer: 'session' } }).pr.writer).toBe('auto')
  })

  it('reads a file written when auto-fix and merge-when-green existed (PRD v1.261)', () => {
    const pr = sanitizeSettings({ pr: { autoFix: true, mergeWhenGreen: true, maxAutoFixes: 9, bots: ['copilot'], evidence: false } }).pr
    expect(pr).toEqual({ ...DEFAULT_SETTINGS.pr, evidence: false })
  })
})

describe('设置 · 手机 (PRD F22)', () => {
  it('starts off on port 7429 with push on, and keeps the port a whole unprivileged number', () => {
    expect(DEFAULT_SETTINGS.remote).toEqual({ enabled: false, port: 7429, push: true })
    expect(applySettingsPatch(DEFAULT_SETTINGS, { remote: { enabled: true } }).remote).toEqual({ enabled: true, port: 7429, push: true })
    expect(applySettingsPatch(DEFAULT_SETTINGS, { remote: { port: 80 } }).remote.port).toBe(7429)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { remote: { port: 8123.5 } }).remote.port).toBe(7429)
    expect(applySettingsPatch(DEFAULT_SETTINGS, { remote: { port: 9000, enabled: 'yes' } }).remote).toEqual({ enabled: false, port: 9000, push: true })
  })
})

describe('设置 · 外观 · 对话 (PRD v1.127; v1.263, v1.267)', () => {
  it('starts with the narrow column at 14 px', () => {
    expect(DEFAULT_SETTINGS.appearance.chat).toEqual({ width: 'narrow', fontWeight: 400, fontSize: 14 })
  })

  it('clamps and rejects field by field', () => {
    expect(sanitizeSettings({ appearance: { chat: { width: 'huge', fontSize: 40 } } }).appearance.chat).toEqual({ width: 'narrow', fontWeight: 400, fontSize: 18 })
  })

  it('merges a patch of one chat field into the rest', () => {
    const next = applySettingsPatch(DEFAULT_SETTINGS, { appearance: { chat: { width: 'wide' } } })
    expect(next.appearance.chat).toEqual({ ...DEFAULT_SETTINGS.appearance.chat, width: 'wide' })
  })
})

describe('设置 · 自动化 · 电源 (PRD v1.238)', () => {
  it('keeps the Mac awake by default', () => {
    expect(DEFAULT_SETTINGS.power).toEqual({ keepAwake: true })
  })
  it('falls back to true for a non-boolean', () => {
    expect(sanitizeSettings({ power: { keepAwake: 'no' } }).power.keepAwake).toBe(true)
    expect(sanitizeSettings({ power: 3 }).power.keepAwake).toBe(true)
  })
  it('merges a patch', () => {
    expect(applySettingsPatch(DEFAULT_SETTINGS, { power: { keepAwake: false } }).power.keepAwake).toBe(false)
  })
})
