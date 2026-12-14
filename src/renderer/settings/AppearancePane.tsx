// 设置 · 外观 (Figma 123G, PRD v1.263 / v1.267): one page — the interface language and theme, the terminal's type, the
// chat's size, weight and width, screen reader mode — with a terminal preview beside it. Colours and material are not
// choices: there is one light and one dark palette.
import { useMemo } from 'react'
import type { AppearancePatch, AppearanceSettings, ChatWeight, ChatWidth } from '@shared/settings'
import { defineMessages, withLang, type LanguagePreference } from '@shared/i18n'
import { Segmented } from '../ui/Segmented'
import { useLang, useMessages } from '../ui/i18n'
import { PreviewPage, Row, Section, Select, Toggle, type SelectOption } from './controls'
import { CHAT_SIZE_OPTIONS, CHAT_WEIGHT_OPTIONS, CHAT_WIDTH_OPTIONS, THEME_OPTIONS, cjkOptions, fontSizeOptions, formatLineHeight, latinOption, lineHeightOptions, previewCaption } from './appearance-form'
import { withCurrent } from './fonts'
import { useFontCatalog } from './local-fonts'
import { PreviewTerminal } from './PreviewTerminal'
import styles from './AppearancePane.module.css'

const M = defineMessages({
  zh: {
    title: '外观',
    general: '通用',
    interfaceLanguage: '界面语言',
    system: '跟随系统',
    chinese: '中文',
    english: 'English',
    theme: '主题',
    terminal: '终端',
    latinFont: '英文字体',
    cjkFont: '中文字体',
    searchFont: '搜索或输入字体名',
    size: '字号',
    lineHeight: '行高',
    ligatures: '连字',
    noFontList: '无法读取已安装的字体列表。可以直接在字体菜单中输入字体名称。',
    chat: '对话',
    chatSize: '对话字号',
    weight: '字重',
    chatWidth: '对话宽度',
    accessibility: '辅助功能',
    screenReader: '读屏模式'
  },
  en: {
    title: 'Appearance',
    general: 'General',
    interfaceLanguage: 'Interface language',
    system: 'System',
    chinese: '中文',
    english: 'English',
    theme: 'Theme',
    terminal: 'Terminal',
    latinFont: 'English font',
    cjkFont: 'Chinese font',
    searchFont: 'Search or type a font name',
    size: 'Size',
    lineHeight: 'Line height',
    ligatures: 'Ligatures',
    noFontList: 'Can’t read the list of installed fonts. You can type a font name in the font menu.',
    chat: 'Chat',
    chatSize: 'Chat font size',
    weight: 'Weight',
    chatWidth: 'Chat width',
    accessibility: 'Accessibility',
    screenReader: 'Screen reader mode'
  }
})

export function AppearancePane({ appearance, update }: { appearance: AppearanceSettings; update: (patch: AppearancePatch) => void }) {
  const { catalog, access } = useFontCatalog()
  const m = useMessages(M)
  // The Chinese menu's group headings are in the interface language.
  const lang = useLang()
  const chat = appearance.chat
  const latinOptions = useMemo(() => withCurrent(catalog.latin, appearance.latinFont).map(latinOption), [catalog.latin, appearance.latinFont])
  const cjk = useMemo(() => withLang(lang, () => cjkOptions(catalog.cjk, appearance.cjkFont)), [catalog.cjk, appearance.cjkFont, lang])
  const sizeOptions = useMemo<SelectOption[]>(
    () => fontSizeOptions(appearance.fontSize).map((size) => ({ value: String(size), label: String(size) })),
    [appearance.fontSize]
  )
  const lineHeights = useMemo<SelectOption[]>(
    () => lineHeightOptions(appearance.lineHeight).map((value) => ({ value: String(value), label: formatLineHeight(value) })),
    [appearance.lineHeight]
  )
  // Each language's own name, whatever the interface shows (Figma 89).
  const languageOptions: ReadonlyArray<{ value: LanguagePreference; label: string }> = [
    { value: 'system', label: m.system },
    { value: 'zh', label: m.chinese },
    { value: 'en', label: m.english }
  ]

  return (
    <PreviewPage title={m.title} preview={<PreviewTerminal appearance={appearance} />} caption={previewCaption(appearance)}>
      <Section title={m.general}>
        <Row label={m.interfaceLanguage} id="language">
          <Select label={m.interfaceLanguage} value={appearance.language} options={languageOptions} onChange={(language) => update({ language: language as LanguagePreference })} />
        </Row>
        <Row label={m.theme} id="theme">
          <Segmented label={m.theme} value={appearance.theme} options={THEME_OPTIONS} onChange={(theme) => update({ theme })} />
        </Row>
      </Section>

      <Section title={m.terminal} after={(access === 'denied' || access === 'unsupported') && <p className={styles.hint}>{m.noFontList}</p>}>
        <Row label={m.latinFont} id="latinFont">
          <Select
            label={m.latinFont}
            value={appearance.latinFont}
            options={latinOptions}
            allowCustom
            placeholder={m.searchFont}
            onChange={(latinFont) => update({ latinFont })}
          />
        </Row>
        <Row label={m.cjkFont} id="cjkFont">
          <Select
            label={m.cjkFont}
            value={appearance.cjkFont}
            options={cjk}
            allowCustom
            placeholder={m.searchFont}
            onChange={(cjkFont) => update({ cjkFont })}
          />
        </Row>
        <Row label={m.size} id="fontSize">
          <Select label={m.size} narrow value={String(appearance.fontSize)} options={sizeOptions} onChange={(size) => update({ fontSize: Number(size) })} />
        </Row>
        <Row label={m.lineHeight} id="lineHeight">
          <Select label={m.lineHeight} narrow value={String(appearance.lineHeight)} options={lineHeights} onChange={(lineHeight) => update({ lineHeight: Number(lineHeight) })} />
        </Row>
        <Row label={m.ligatures} id="ligatures">
          <Toggle label={m.ligatures} checked={appearance.ligatures} onChange={(ligatures) => update({ ligatures })} />
        </Row>
      </Section>

      <Section title={m.chat}>
        <Row label={m.chatSize} id="chatFontSize">
          <Select label={m.chatSize} narrow value={String(chat.fontSize)} options={CHAT_SIZE_OPTIONS} onChange={(size) => update({ chat: { fontSize: Number(size) } })} />
        </Row>
        <Row label={m.weight} id="chatWeight">
          <Segmented label={m.weight} value={`${chat.fontWeight}`} options={CHAT_WEIGHT_OPTIONS} onChange={(weight) => update({ chat: { fontWeight: Number(weight) as ChatWeight } })} />
        </Row>
        <Row label={m.chatWidth} id="chatWidth">
          <Select label={m.chatWidth} value={chat.width} options={CHAT_WIDTH_OPTIONS} onChange={(width) => update({ chat: { width: width as ChatWidth } })} />
        </Row>
      </Section>

      <Section title={m.accessibility}>
        <Row label={m.screenReader} id="screenReader">
          <Toggle label={m.screenReader} checked={appearance.screenReader} onChange={(screenReader) => update({ screenReader })} />
        </Row>
      </Section>
    </PreviewPage>
  )
}
