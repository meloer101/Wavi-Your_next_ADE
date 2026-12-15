// What the iPhone app (ios/, PRD F22) takes from the desktop instead of keeping its own copy: status words, agent names
// and marks, the icons it uses (Hugeicons, src/renderer/ui/glyphs.ts), the words of generated branch names and the
// link's limits, and the words and icons of a chat's tool rows (the desktop's gui/model.ts). The native Mac app (mac/, PRD §6.21)
// takes the agent marks the same way, in their brand colours where the pack has them (PRD v1.336). This test writes
// them into ios/ and mac/ from the shared modules and fails when the files there differ, so the Swift apps cannot drift;
// `WAVI_WRITE_PHONE_ASSETS=1 npx vitest run src/main/remote/phone-assets.test.ts` writes them after a change here.
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { AGENT_ICON_COLOR_SVG } from '../../shared/agent-icon-color-svg'
import { AGENT_ICON_SVG } from '../../shared/agent-icon-svg'
import { agentName, CLI_AGENTS } from '../../shared/agents'
import { withLang, type Lang } from '../../shared/i18n'
import { ADJECTIVES, NOUNS } from '../../shared/new-session'
import { DEFAULT_REMOTE_PORT, PAIRING_ALPHABET, PAIRING_CODE_LENGTH, REMOTE_LIMITS, REMOTE_PROTOCOL } from '../../shared/remote'
import { STATUS_LABEL } from '../../shared/session-status'
import { GLYPH_STROKE_WIDTH, GLYPH_VIEW_BOX, glyphElements, type GlyphName } from '../../renderer/ui/glyphs'
import { GROUP_WORDS, phoneToolWords, TOOL_ICONS } from '../../renderer/gui/model'

const IOS = join(__dirname, '../../../ios/Wavi')
const SHARED = join(IOS, 'Resources/Shared.json')
const MARKS = join(IOS, 'Assets.xcassets/Agents')
const ICONS = join(IOS, 'Assets.xcassets/Icons')
const MAC_MARKS = join(__dirname, '../../../mac/WaviMac/Assets.xcassets/Agents')
/** The icons the app draws, by asset name (`Image("Icons/git-branch")`): the glyphs of ui/glyphs.ts by name. */
const ICON_NAMES: Record<string, GlyphName> = {
  'arrow-left': 'ArrowLeft',
  'arrow-up': 'ArrowUp',
  bot: 'Bot',
  brain: 'Brain',
  camera: 'Camera',
  check: 'Check',
  copy: 'Copy',
  'chevron-down': 'ChevronDown',
  'chevron-left': 'ChevronLeft',
  'chevron-right': 'ChevronRight',
  circle: 'Circle',
  'circle-dot': 'CircleDot',
  'clipboard-list': 'ClipboardList',
  'external-link': 'ExternalLink',
  file: 'File',
  'file-plus': 'FilePlus',
  'file-text': 'FileText',
  'folder-search': 'FolderSearch',
  'git-branch': 'GitBranch',
  'git-pull-request': 'GitPullRequest',
  'git-pull-request-draft': 'GitPullRequestDraft',
  globe: 'Globe',
  image: 'Image',
  'layout-list': 'LayoutList',
  'list-todo': 'ListTodo',
  'message-square': 'MessageSquare',
  'move-right': 'ArrowRight',
  pencil: 'Pencil',
  plus: 'Plus',
  search: 'Search',
  smartphone: 'Smartphone',
  sparkles: 'Sparkles',
  square: 'SquareOutline',
  'square-check': 'SquareCheck',
  'square-terminal': 'SquareTerminal',
  stop: 'Square',
  terminal: 'Terminal',
  toggle: 'ToggleLeft',
  trash: 'Trash2',
  'triangle-alert': 'TriangleAlert',
  'user-round': 'UserRound',
  wrench: 'Wrench',
  x: 'X'
}
const WRITE = process.env.WAVI_WRITE_PHONE_ASSETS === '1'
const TOKENS = join(__dirname, '../../renderer/styles/tokens.css')
/** The colours that mean something (status, diff): the phone reads them from Shared.json so the two apps agree. */
const MEANING_TOKENS = [
  'status-working',
  'status-attention',
  'status-attention-bg',
  'status-done',
  'status-error',
  'status-idle',
  'diff-add-fg',
  'diff-add-bg',
  'diff-del-fg',
  'diff-del-bg',
  // 看板 · 进度's cards take the desktop board's fills and their quieter line colour (PRD F22 v1.229 ②).
  'card-attention',
  'card-attention-hover',
  'card-attention-meta',
  'card-error',
  'card-error-hover',
  'card-error-meta',
  'card-review',
  'card-review-hover',
  'card-review-meta',
  'card-working',
  'card-working-hover',
  'card-working-meta',
  'card-idle',
  'card-idle-hover',
  'card-idle-meta'
]

/** `--name: #rrggbb[aa]` from the dark (`:root[data-theme='dark']`) and light (`:root[data-theme='light']`) blocks of tokens.css. */
function meaningColors(): Record<string, { dark: string; light: string }> {
  const css = readFileSync(TOKENS, 'utf8')
  const block = (theme: 'dark' | 'light'): string => {
    const start = css.indexOf(`:root[data-theme='${theme}'] {`)
    if (start < 0) throw new Error(`tokens.css has no ${theme} block`)
    return css.slice(start, css.indexOf('}', start))
  }
  const value = (text: string, name: string): string => {
    const found = new RegExp(`--${name}:\\s*(#[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?);`).exec(text)
    if (!found) throw new Error(`tokens.css has no --${name}`)
    return found[1]!.toLowerCase()
  }
  const dark = block('dark')
  const light = block('light')
  return Object.fromEntries(MEANING_TOKENS.map((name) => [name, { dark: value(dark, name), light: value(light, name) }]))
}

/** `{ zh, en }`, each built with that language current. */
const byLang = <T>(build: () => T): Record<Lang, T> => ({ zh: withLang('zh', build), en: withLang('en', build) })

/** A chat's tool rows as the desktop words and draws them (PRD v1.266 ⑦): gui/model.ts is their one source. */
function toolWords(): unknown {
  return { icons: TOOL_ICONS, kinds: GROUP_WORDS, ...byLang(phoneToolWords) }
}

function shared(): string {
  const value = {
    note: 'Generated by src/main/remote/phone-assets.test.ts from src/shared and the desktop UI. Do not edit.',
    colors: meaningColors(),
    // Both languages: the phone shows the one iOS picked for it (PRD F22), whatever the Mac's is.
    statusLabel: byLang(() => ({ ...STATUS_LABEL })),
    agents: [...CLI_AGENTS.map((id) => ({ id, name: byLang(() => agentName(id)), mark: AGENT_ICON_SVG[id] !== undefined })), { id: 'shell', name: byLang(() => agentName('shell')), mark: false }],
    branchWords: { adjectives: ADJECTIVES, nouns: NOUNS },
    toolWords: toolWords(),
    limits: REMOTE_LIMITS,
    pairing: { alphabet: PAIRING_ALPHABET, length: PAIRING_CODE_LENGTH, defaultPort: DEFAULT_REMOTE_PORT },
    protocol: REMOTE_PROTOCOL
  }
  return JSON.stringify(value, null, 2) + '\n'
}

/** One imageset per SVG, drawn as a template so it takes the colour of the text around it (Figma 34K). */
function imagesets(svgs: Record<string, string>): Record<string, string> {
  const files: Record<string, string> = {
    'Contents.json': JSON.stringify({ info: { author: 'xcode', version: 1 }, properties: { 'provides-namespace': true } }, null, 2) + '\n'
  }
  for (const [id, svg] of Object.entries(svgs)) {
    files[`${id}.imageset/${id}.svg`] = svg.replaceAll('currentColor', '#000000') + '\n'
    files[`${id}.imageset/Contents.json`] =
      JSON.stringify(
        {
          images: [{ filename: `${id}.svg`, idiom: 'universal' }],
          info: { author: 'xcode', version: 1 },
          properties: { 'preserves-vector-representation': true, 'template-rendering-intent': 'template' }
        },
        null,
        2
      ) + '\n'
  }
  return files
}

/**
 * Path data spelled out for iOS's SVG reader (CoreSVG), which draws pieces of a mark wrongly otherwise: arc flags
 * written flush with the next number (`a6 6 0 013 4` is flags 0, 1 then x 3) get separators, and the root's
 * `fill-rule` is repeated on every path, which does not inherit it there.
 */
function forCoreSvg(svg: string): string {
  const rule = /<svg[^>]*\sfill-rule="([a-z]+)"/.exec(svg)?.[1]
  return svg.replace(/<path\b([^>]*?)\sd="([^"]*)"/g, (_whole, attrs: string, d: string) => {
    const withRule = rule && !/fill-rule=/.test(attrs) ? `${attrs} fill-rule="${rule}"` : attrs
    return `<path${withRule} d="${spellPath(d)}"`
  })
}

function spellPath(d: string): string {
  const number = /^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?/
  const out: string[] = []
  let command = ''
  let param = 0
  let i = 0
  while (i < d.length) {
    const ch = d[i]!
    if (/[\s,]/.test(ch)) {
      i++
    } else if (/[a-zA-Z]/.test(ch)) {
      command = ch
      param = 0
      out.push(ch)
      i++
    } else if ((command === 'a' || command === 'A') && (param % 7 === 3 || param % 7 === 4)) {
      out.push(ch)
      param++
      i++
    } else {
      const found = number.exec(d.slice(i))
      if (!found) throw new Error(`unreadable path data at ${i}: ${d.slice(i, i + 20)}`)
      out.push(found[0])
      param++
      i += found[0].length
    }
  }
  return out.join(' ')
}

const marks = () => imagesets(Object.fromEntries(Object.entries(AGENT_ICON_SVG).filter((e): e is [string, string] => e[1] !== undefined).map(([id, svg]) => [id, forCoreSvg(svg)])))

/**
 * The Mac app's marks (PRD v1.336): an agent the pack has in colour gets its colour file, drawn as it is (`original`);
 * the rest are the phone's one-colour templates. A `currentColor` part of a colour file (Kimi's letter) follows the
 * text: black, and white under the dark appearance.
 */
function macMarks(): Record<string, string> {
  const files = marks()
  for (const [id, svg] of Object.entries(AGENT_ICON_COLOR_SVG)) {
    if (svg === undefined) continue
    const spelled = forCoreSvg(svg)
    const dark = spelled.includes('currentColor')
    files[`${id}.imageset/${id}.svg`] = spelled.replaceAll('currentColor', '#000000') + '\n'
    if (dark) files[`${id}.imageset/${id}-dark.svg`] = spelled.replaceAll('currentColor', '#FFFFFF') + '\n'
    const darkImage = { appearances: [{ appearance: 'luminosity', value: 'dark' }], filename: `${id}-dark.svg`, idiom: 'universal' }
    files[`${id}.imageset/Contents.json`] =
      JSON.stringify(
        {
          images: [{ filename: `${id}.svg`, idiom: 'universal' }, ...(dark ? [darkImage] : [])],
          info: { author: 'xcode', version: 1 },
          properties: { 'preserves-vector-representation': true, 'template-rendering-intent': 'original' }
        },
        null,
        2
      ) + '\n'
  }
  return files
}

/** The desktop's glyphs at 24 pt (the desktop's stroke width), path data spelled for CoreSVG. */
const iconSvg = (glyph: GlyphName) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="${GLYPH_VIEW_BOX}" fill="none" stroke="currentColor" stroke-width="${GLYPH_STROKE_WIDTH}" stroke-linecap="round" stroke-linejoin="round">${glyphElements(glyph)
    .map(({ tag, attrs }) => `<${tag} ${Object.entries(attrs).map(([k, v]) => `${k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}="${v}"`).join(' ')}/>`)
    .join('')}</svg>`

const icons = () => imagesets(Object.fromEntries(Object.entries(ICON_NAMES).map(([name, glyph]) => [name, forCoreSvg(iconSvg(glyph))])))

function sync(dir: string, want: Record<string, string>): void {
  if (WRITE) {
    rmSync(dir, { recursive: true, force: true })
    for (const [path, text] of Object.entries(want)) {
      mkdirSync(join(dir, path, '..'), { recursive: true })
      writeFileSync(join(dir, path), text)
    }
  }
  expect(listed(dir).sort()).toEqual(Object.keys(want).sort())
  for (const [path, text] of Object.entries(want)) expect(readFileSync(join(dir, path), 'utf8')).toBe(text)
}

const listed = (dir: string, prefix = ''): string[] =>
  existsSync(dir) ? readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? listed(join(dir, e.name), `${prefix}${e.name}/`) : [`${prefix}${e.name}`])) : []

describe('the iPhone app’s copy of src/shared', () => {
  it('ios/Wavi/Resources/Shared.json', () => {
    if (WRITE) writeFileSync(SHARED, shared())
    expect(readFileSync(SHARED, 'utf8')).toBe(shared())
  })

  it('has an icon asset for every tool’s icon', () => {
    expect(Object.values(TOOL_ICONS).filter((icon) => !Object.hasOwn(ICON_NAMES, icon))).toEqual([])
  })

  it('ios/Wavi/Assets.xcassets/Agents', () => sync(MARKS, marks()))

  it('ios/Wavi/Assets.xcassets/Icons', () => sync(ICONS, icons()))

  it('mac/WaviMac/Assets.xcassets/Agents', () => sync(MAC_MARKS, macMarks()))
})
