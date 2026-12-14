// Dead styles fail the check: a class nobody applies, a token nobody reads, an attribute selector nobody sets. Reads the
// sources from disk in node (type-checked with the node config, like token-usage.test.ts).
import { readdirSync, readFileSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

const REPO = join(__dirname, '..', '..', '..')
const SRC = join(REPO, 'src')
const RENDERER = join(SRC, 'renderer')
const TOKENS = join(__dirname, 'tokens.css')

function walk(dir: string, keep: (path: string) => boolean): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) return entry.name === 'node_modules' ? [] : walk(path, keep)
    return keep(path) ? [path] : []
  })
}

const read = (path: string): string => readFileSync(path, 'utf8')
const rel = (path: string): string => relative(REPO, path)
const stripCss = (css: string): string => css.replace(/\/\*[\s\S]*?\*\//g, '')

const isTest = (path: string): boolean => /\.test\.tsx?$/.test(path)
/** Code that runs in the app (tests do not count as readers or writers). */
const isCode = (path: string): boolean => /\.tsx?$/.test(path) && !isTest(path) && !path.endsWith('.d.ts')

const cssFiles = walk(RENDERER, (path) => path.endsWith('.css'))
const moduleCss = cssFiles.filter((path) => path.endsWith('.module.css'))
const codeFiles = walk(SRC, isCode)
const rendererCode = codeFiles.filter((path) => path.startsWith(RENDERER))

/** Selector text of every rule: what stands before each `{`, down to the previous `;`, `{` or `}`. */
export function selectors(css: string): string[] {
  const out: string[] = []
  const text = stripCss(css).replace(/url\([^)]*\)|"[^"]*"|'[^']*'/g, '')
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '{') {
      out.push(text.slice(start, i))
      start = i + 1
    } else if (c === '}' || c === ';') start = i + 1
  }
  return out.filter((prelude) => !prelude.trim().startsWith('@'))
}

/** Class names a module defines (`:global(.x)` is another library's class, not the module's). */
export function classesOf(css: string): string[] {
  const names = new Set<string>()
  for (const selector of selectors(css).map((prelude) => prelude.replace(/:global\([^)]*\)/g, ''))) for (const match of selector.matchAll(/\.([A-Za-z_][\w-]*)/g)) names.add(match[1]!)
  return [...names]
}

/** Classes a module's rules compose from itself (`composes: a b;`): applied through the class that composes them. */
export function composedClasses(css: string): Set<string> {
  const names = new Set<string>()
  for (const match of stripCss(css).matchAll(/composes:\s*([^;}]+?)(?:\s+from\s+\S+)?\s*[;}]/g)) for (const name of match[1]!.split(/\s+/)) names.add(name)
  return names
}

/** The classes `text` (the module at `from`) composes out of the module at `target`. */
function composedFrom(text: string, from: string, target: string): string[] {
  const matches = stripCss(text).matchAll(/composes:\s*([^;}]+?)\s+from\s+['"]([^'"]+)['"]/g)
  return [...matches].filter((m) => resolve(dirname(from), m[2]!) === target).flatMap((m) => m[1]!.split(/\s+/))
}

/** The names a source file reads from the module it imports as `ident`. */
export function readNames(source: string, ident: string): Set<string> {
  const names = new Set<string>()
  const member = new RegExp(`\\b${ident}\\.([A-Za-z_][\\w-]*)|\\b${ident}\\[\\s*['"]([\\w-]+)['"]\\s*\\]`, 'g')
  for (const match of source.matchAll(member)) names.add((match[1] ?? match[2])!)
  for (const match of source.matchAll(new RegExp(`const\\s*\\{([^}]*)\\}\\s*=\\s*${ident}\\b`, 'g'))) {
    for (const part of match[1]!.split(',')) names.add(part.split(':')[0]!.trim())
  }
  return names
}

/** `styles[expr]` with a computed key: the module's classes cannot be checked one by one, so it is skipped. */
export const computedRead = (source: string, ident: string): boolean => new RegExp(`\\b${ident}\\[(?!\\s*['"])`).test(source)

describe('every class in a CSS module is applied (a)', () => {
  it('finds the classes, compositions and reads it relies on', () => {
    expect(classesOf('.a:hover .b, .c :global(.lib) { x: 1.5px; background: url(a.png) }\n@keyframes k { 0% { x: 1 } }\n@media (x) { .d { y: 2 } }').sort()).toEqual(['a', 'b', 'c', 'd'])
    expect([...composedClasses('.a { composes: b c; color: red }')].sort()).toEqual(['b', 'c'])
    expect([...readNames("styles.a + styles['b-c'] + other.d; const { e, f: g } = styles", 'styles')].sort()).toEqual(['a', 'b-c', 'e', 'f'])
    expect([computedRead('styles[`tone-${x}`]', 'styles'), computedRead('styles[kind]', 'styles'), computedRead("styles['a']", 'styles'), computedRead('mystyles[k]', 'styles')]).toEqual([true, true, false, false])
  })

  it('has no class that no importing file reads', () => {
    const importers = new Map<string, { source: string; ident: string }[]>()
    for (const file of rendererCode) {
      const source = read(file)
      for (const match of source.matchAll(/import\s+([A-Za-z_]\w*)\s+from\s+'(\.[^']*\.module\.css)'/g)) {
        const target = resolve(dirname(file), match[2]!)
        importers.set(target, [...(importers.get(target) ?? []), { source, ident: match[1]! }])
      }
    }
    const dead: string[] = []
    for (const css of moduleCss) {
      if ((importers.get(css) ?? []).some(({ source, ident }) => computedRead(source, ident))) continue
      const text = read(css)
      const used = composedClasses(text)
      // `composes: x from './this.module.css'` in another module reads the class too.
      for (const other of moduleCss) for (const name of composedFrom(read(other), other, css)) used.add(name)
      for (const { source, ident } of importers.get(css) ?? []) for (const name of readNames(source, ident)) used.add(name)
      for (const name of classesOf(text)) if (!used.has(name)) dead.push(`${rel(css)}: .${name}`)
    }
    expect(dead, 'classes defined in a CSS module that no file importing it reads as styles.<name>: delete them').toEqual([])
  })
})

/** Tokens set from a template string, so no `var(--name` or `'--name'` spells them out (checked with rg before listing). */
const DYNAMIC_TOKENS: { prefix: string; reason: string }[] = [
  { prefix: '--lane-', reason: 'src/renderer/panels/git/graph-model.ts builds `--lane-${n}` for the graph lanes' }
]

/** Tokens only the iPhone app reads: it takes them from Shared.json (src/main/remote/phone-assets.test.ts). */
const PHONE_TOKENS = ['--status-attention-bg', '--card-attention-hover', '--card-error-hover', '--card-review-hover', '--card-working-hover', '--card-idle-hover']

describe('every token in tokens.css is read (b)', () => {
  it('has no custom property that nothing reads', () => {
    const defined = new Set([...stripCss(read(TOKENS)).matchAll(/(--[A-Za-z][\w-]*)\s*:/g)].map((match) => match[1]!))
    const readers = [...cssFiles, ...walk(SRC, (path) => /\.(tsx?|html)$/.test(path)), ...walk(join(REPO, 'resources'), (path) => /\.(css|js|html|ts|mjs)$/.test(path))]
      .filter((path) => !isTest(path) && path !== TOKENS)
      .map(read)
      .join('\n')
    // Tokens that read other tokens (`--a: var(--b)`) count as readers too: take the tokens file's own var() uses.
    const own = [...stripCss(read(TOKENS)).matchAll(/var\(\s*(--[\w-]+)/g)].map((match) => match[1]!)
    const dead = [...defined].filter((name) => {
      if (DYNAMIC_TOKENS.some((dynamic) => name.startsWith(dynamic.prefix))) return false
      if (own.includes(name) || PHONE_TOKENS.includes(name)) return false
      return !new RegExp(`var\\(\\s*${name}(?![\\w-])|['"\`]${name}(?![\\w-])`).test(readers)
    })
    expect(dead.map((name) => `src/renderer/styles/tokens.css: ${name}`), 'tokens nothing reads through var(--name) or by name from TS: delete them').toEqual([])
  })
})

/** Attribute selectors kept although nothing sets them, with the reason. */
const KEPT_WITHOUT_WRITER: Record<string, string> = {}

const kebab = (camel: string): string => camel.replace(/[A-Z]/g, (letter) => `-${letter.toLowerCase()}`)

describe('every [data-*] selector has a writer (c)', () => {
  it('has no attribute selector that nothing sets', () => {
    const writers = new Set<string>()
    for (const file of codeFiles.concat(walk(join(REPO, 'resources'), (path) => /\.(js|html)$/.test(path)))) {
      const source = read(file)
      // `data-foo` as a JSX attribute, an object key or a setAttribute name; a `[data-foo]` query only reads it.
      for (const match of source.matchAll(/(?<![\w[-])(data-[a-z][\w-]*)(?![\w-])/g)) writers.add(match[1]!)
      for (const match of source.matchAll(/dataset\.([A-Za-z]\w*)|dataset\[\s*['"]([A-Za-z]\w*)['"]\s*\]/g)) writers.add(`data-${kebab((match[1] ?? match[2])!)}`)
    }
    const dead: string[] = []
    for (const css of cssFiles) {
      const names = new Set<string>()
      for (const selector of selectors(read(css))) for (const match of selector.matchAll(/\[\s*(data-[a-z][\w-]*)/g)) names.add(match[1]!)
      for (const name of names) if (!writers.has(name) && !KEPT_WITHOUT_WRITER[name]) dead.push(`${rel(css)}: [${name}]`)
    }
    expect(dead, 'attribute selectors with no data-x= / dataset.x / setAttribute writer: delete the rule').toEqual([])
  })
})
