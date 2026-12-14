// Pure form ↔ settings mapping for the 外观 page (Figma 123D).
import { CHAT_WEIGHTS, LIMITS, type AppearanceSettings, type ChatWeight, type ChatWidth, type ThemePreference } from '@shared/settings'
import { defineMessages, localized } from '@shared/i18n'
import type { SelectOption } from './controls'
import { CJK_SAMPLE, LATIN_SAMPLE, cssFamily, groupCjkFamilies, withCurrent } from './fonts'

const FONT_SIZES = [10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28]

/** Font size menu: the presets within LIMITS plus the current value if it is not a preset. */
export function fontSizeOptions(current: number): number[] {
  const sizes = FONT_SIZES.filter((size) => size >= LIMITS.fontSize.min && size <= LIMITS.fontSize.max)
  return sizes.includes(current) ? sizes : [...sizes, current].sort((a, b) => a - b)
}

/** "Variable" is an implementation detail of the bundled family; hide it from the UI. */
export function displayFamily(family: string): string {
  return family.replace(/\s+Variable$/i, '')
}

/** Caption under the preview: "JetBrains Mono 13 · PingFang SC · 1.40". */
export function previewCaption(a: Pick<AppearanceSettings, 'latinFont' | 'cjkFont' | 'fontSize' | 'lineHeight'>): string {
  return `${displayFamily(a.latinFont)} ${a.fontSize} · ${displayFamily(a.cjkFont)} · ${a.lineHeight.toFixed(2)}`
}

/** 行高 menu: every 0.05 within LIMITS, plus the current value if it is between two steps. */
export function lineHeightOptions(current: number): number[] {
  const { min, max } = LIMITS.lineHeight
  const steps = Array.from({ length: Math.round((max - min) * 20) + 1 }, (_, i) => Math.round((min + i * 0.05) * 100) / 100)
  return steps.includes(current) ? steps : [...steps, current].sort((a, b) => a - b)
}

/** `1.0`, `1.05`, `1.2` (Figma 138N). */
export function formatLineHeight(value: number): string {
  return value.toFixed(2).replace(/0$/, '')
}

export const THEME_OPTIONS: ReadonlyArray<{ value: ThemePreference; label: string }> = localized(
  defineMessages<ReadonlyArray<{ value: ThemePreference; label: string }>>({
    zh: [
      { value: 'system', label: '跟随系统' },
      { value: 'light', label: '浅色' },
      { value: 'dark', label: '深色' }
    ],
    en: [
      { value: 'system', label: 'System' },
      { value: 'light', label: 'Light' },
      { value: 'dark', label: 'Dark' }
    ]
  })
)

// --- 对话 (PRD F23 v1.127, Figma 123D) ------------------------------------------------------------------------------

export const CHAT_WIDTH_OPTIONS: ReadonlyArray<{ value: ChatWidth; label: string }> = localized(
  defineMessages<ReadonlyArray<{ value: ChatWidth; label: string }>>({
    zh: [
      { value: 'narrow', label: '窄' },
      { value: 'medium', label: '中' },
      { value: 'wide', label: '宽' },
      { value: 'full', label: '铺满' }
    ],
    en: [
      { value: 'narrow', label: 'Narrow' },
      { value: 'medium', label: 'Medium' },
      { value: 'wide', label: 'Wide' },
      { value: 'full', label: 'Full' }
    ]
  })
)

const WEIGHT_NAMES = defineMessages<Record<ChatWeight, string>>({
  zh: { 300: '细', 400: '常规', 500: '中等' },
  en: { 300: 'Light', 400: 'Regular', 500: 'Medium' }
})
const weightOptions = (names: Record<ChatWeight, string>): ReadonlyArray<{ value: `${ChatWeight}`; label: string }> =>
  CHAT_WEIGHTS.map((weight) => ({ value: `${weight}` as const, label: names[weight] }))
export const CHAT_WEIGHT_OPTIONS: ReadonlyArray<{ value: `${ChatWeight}`; label: string }> = localized({
  zh: weightOptions(WEIGHT_NAMES.zh),
  en: weightOptions(WEIGHT_NAMES.en)
})

export const CHAT_SIZE_OPTIONS: ReadonlyArray<{ value: string; label: string }> = Array.from(
  { length: LIMITS.chatFontSize.max - LIMITS.chatFontSize.min + 1 },
  (_, i) => String(LIMITS.chatFontSize.min + i)
).map((size) => ({ value: size, label: size }))

/** 终端's English font menu: each family drawn in itself. */
export function latinOption(family: string): SelectOption {
  const face = { fontFamily: cssFamily(family, 'monospace') }
  return { value: family, label: displayFamily(family), labelStyle: face, sample: LATIN_SAMPLE, sampleStyle: face }
}

/** The Chinese font menu, grouped by language, with the current family kept even if it is not installed. */
export function cjkOptions(installed: readonly string[], current: string): SelectOption[] {
  return groupCjkFamilies(withCurrent(installed, current)).map(({ family, group }) => {
    // PingFang SC stays in the stack so a missing glyph never falls back to a Japanese face.
    const face = { fontFamily: cssFamily(family, '"PingFang SC", sans-serif') }
    return { value: family, label: displayFamily(family), labelStyle: face, sample: CJK_SAMPLE, sampleStyle: face, group }
  })
}
