// Code colored by its language (PRD F23, Figma 90C): a GUI session's Markdown code blocks, diffs and file-link card,
// and the Files panel's preview. lowlight (highlight.js grammars, the common set) splits code into scopes; each token
// keeps its scope's names (`keyword`, `title class`, `title function` …), which Chat.module.css colors with the
// terminal theme's colors, so a theme switch needs no new pass. Pure.
import { common, createLowlight } from 'lowlight'

const lowlight = createLowlight(common)

/** Longer code is drawn plain: highlighting stays well under a frame (Codex TUI stops at a similar size). */
export const MAX_HIGHLIGHT_CHARS = 20_000

export interface Token {
  text: string
  /** The highlight scope's names, space-separated (`keyword`, `title class`, `variable language` …); absent for plain text. */
  kind?: string
}

interface HastNode {
  type: string
  value?: string
  properties?: { className?: unknown }
  children?: HastNode[]
}

/** The code as lines of tokens, colored by `language` (a name or alias); null when it is unknown or over `max` characters. */
export function highlightLines(code: string, language: string, max = MAX_HIGHLIGHT_CHARS): Token[][] | null {
  if (code.length > max || !lowlight.registered(language)) return null
  let tree: HastNode
  try {
    tree = lowlight.highlight(language, code) as HastNode
  } catch {
    // A grammar that throws on odd input: the code stays readable, uncolored.
    return null
  }
  const lines: Token[][] = [[]]
  const walk = (node: HastNode, kind: string | undefined): void => {
    if (node.type === 'text') {
      const parts = (node.value ?? '').split('\n')
      parts.forEach((text, i) => {
        if (i > 0) lines.push([])
        if (text) lines[lines.length - 1]!.push(kind ? { text, kind } : { text })
      })
      return
    }
    // The innermost scope decides, as in VS Code: a type inside a function's parameters keeps its own color.
    const own = scopeOf(node)
    for (const child of node.children ?? []) walk(child, own ?? kind)
  }
  walk(tree, undefined)
  return lines
}

/** `hljs-title class_ inherited__` → `title class inherited`: a function and a type are both a `title`, told apart by the rest. */
function scopeOf(node: HastNode): string | undefined {
  const names = node.properties?.className
  if (!Array.isArray(names)) return undefined
  const first = names.findIndex((n) => typeof n === 'string' && n.startsWith('hljs-'))
  if (first < 0) return undefined
  const rest = names.slice(first + 1).filter((n): n is string => typeof n === 'string' && n.endsWith('_'))
  return [(names[first] as string).slice('hljs-'.length), ...rest.map((n) => n.replace(/_+$/, ''))].join(' ')
}

// Extensions whose language is not their own name in highlight.js.
const BY_EXTENSION: Readonly<Record<string, string>> = {
  ts: 'typescript',
  tsx: 'typescript',
  mts: 'typescript',
  cts: 'typescript',
  js: 'javascript',
  jsx: 'javascript',
  mjs: 'javascript',
  cjs: 'javascript',
  py: 'python',
  rb: 'ruby',
  rs: 'rust',
  go: 'go',
  kt: 'kotlin',
  kts: 'kotlin',
  swift: 'swift',
  m: 'objectivec',
  mm: 'objectivec',
  h: 'c',
  hpp: 'cpp',
  cc: 'cpp',
  cs: 'csharp',
  sh: 'bash',
  zsh: 'bash',
  yml: 'yaml',
  md: 'markdown',
  html: 'xml',
  svg: 'xml',
  vue: 'xml',
  css: 'css',
  scss: 'scss',
  json: 'json',
  toml: 'ini',
  sql: 'sql'
}
const BY_NAME: Readonly<Record<string, string>> = { makefile: 'makefile', dockerfile: 'dockerfile' }

/** A file's language by its extension (or name, for a Makefile); undefined when none is known. */
export function languageOfPath(path: string): string | undefined {
  const name = (path.split('/').pop() ?? '').toLowerCase()
  if (Object.hasOwn(BY_NAME, name)) return BY_NAME[name]
  const ext = /\.([a-z0-9]+)$/.exec(name)?.[1]
  if (!ext) return undefined
  const language = Object.hasOwn(BY_EXTENSION, ext) ? BY_EXTENSION[ext]! : ext
  return lowlight.registered(language) ? language : undefined
}
