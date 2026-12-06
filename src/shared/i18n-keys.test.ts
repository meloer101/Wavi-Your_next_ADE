// Every key of every `defineMessages({ zh, en })` table is read somewhere: `.key`, `?.key`, `['key']` or a destructured
// `{ key }` in the file that defines the table or a file that imports it. A key nobody reads is a string nobody sees.
// A table indexed by a computed key (`pick(M)[kind]`, `M.zh[kind]`, or a local holding one of those) is read as a whole
// and not checked key by key: those are the dynamic tables (enum-keyed labels such as M_OPERATION).
import { readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import ts from 'typescript'
import { describe, expect, it } from 'vitest'

const REPO = join(__dirname, '..', '..')
const SRC = join(REPO, 'src')

function walk(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) return entry.name === 'node_modules' ? [] : walk(path)
    return /\.tsx?$/.test(entry.name) && !entry.name.endsWith('.d.ts') ? [path] : []
  })
}

/** Production code only: a test reading a message is not a reader. */
const files = walk(SRC).filter((path) => !/\.test\.tsx?$/.test(path) && path !== join(SRC, 'shared', 'i18n.ts'))
const text = new Map(files.map((path) => [path, readFileSync(path, 'utf8')]))
const rel = (path: string): string => relative(REPO, path)

interface Table {
  file: string
  name: string | null
  line: number
  keys: { key: string; line: number }[]
}

const keyOf = (node: ts.PropertyName | undefined): string | null => (node && (ts.isIdentifier(node) || ts.isStringLiteral(node)) ? node.text : null)

/** The `zh` keys of each `defineMessages(...)` call in `source`, and the constant it is assigned to. */
export function tablesIn(file: string, source: string): Table[] {
  const sf = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, file.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS)
  const tables: Table[] = []
  const visit = (node: ts.Node): void => {
    if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === 'defineMessages') {
      // `const M = defineMessages(...)`, or wrapped: `const LABEL = localized(defineMessages(...))`.
      let parent = node.parent
      while (ts.isCallExpression(parent) && ts.isIdentifier(parent.expression) && parent.expression.text === 'localized') parent = parent.parent
      const name = ts.isVariableDeclaration(parent) && ts.isIdentifier(parent.name) ? parent.name.text : null
      const table: Table = { file, name, line: sf.getLineAndCharacterOfPosition(node.getStart()).line + 1, keys: [] }
      const arg = node.arguments[0]
      if (arg && ts.isObjectLiteralExpression(arg)) {
        for (const property of arg.properties) {
          if (keyOf(property.name) !== 'zh' || !ts.isPropertyAssignment(property) || !ts.isObjectLiteralExpression(property.initializer)) continue
          for (const member of property.initializer.properties) {
            const key = keyOf(member.name)
            if (key) table.keys.push({ key, line: sf.getLineAndCharacterOfPosition(member.getStart()).line + 1 })
          }
        }
      }
      tables.push(table)
    }
    ts.forEachChild(node, visit)
  }
  visit(sf)
  return tables
}

interface Reads {
  /** Names read as `.name`, `?.name`, `['name']` or by an object destructuring, with the line of the `defineMessages` call each read sits in (0: outside any). */
  names: Map<string, Set<number>>
  /** Receivers read by a computed key (`pick(M)[kind]`, `m[key]`), as source text, with the same lines. */
  computed: Map<string, Set<number>>
}

/** Every read in `source`. `M.zh.x` inside another table is a read of M; a table's own use of itself is told apart by line. */
export function readsIn(file: string, source: string): Reads {
  const sf = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, file.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS)
  const reads: Reads = { names: new Map(), computed: new Map() }
  const add = (map: Map<string, Set<number>>, name: string, inside: number): void => {
    const lines = map.get(name) ?? new Set<number>()
    lines.add(inside)
    map.set(name, lines)
  }
  const visit = (node: ts.Node, inside: number): void => {
    if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === 'defineMessages') {
      inside = sf.getLineAndCharacterOfPosition(node.getStart()).line + 1
    } else if (ts.isPropertyAccessExpression(node)) add(reads.names, node.name.text, inside)
    else if (ts.isElementAccessExpression(node)) {
      const arg = node.argumentExpression
      if (ts.isStringLiteralLike(arg)) add(reads.names, arg.text, inside)
      else add(reads.computed, node.expression.getText(), inside)
    } else if (ts.isObjectBindingPattern(node)) {
      for (const element of node.elements) add(reads.names, (element.propertyName ?? element.name).getText(), inside)
    }
    ts.forEachChild(node, (child) => visit(child, inside))
  }
  visit(sf, 0)
  return reads
}

/** Whether `name` is read in `reads` anywhere but inside the table that starts on `ownLine` (when it is this file's). */
const readIn = (map: Map<string, Set<number>>, name: string, ownLine: number | null): boolean => [...(map.get(name) ?? [])].some((line) => line !== ownLine || line === 0)

/**
 * Whether a computed read in `reads` indexes this table: through `pick(M)[x]`, `useMessages(M)[x]`, `localized(M)[x]`, `M.zh[x]`, `M[x]`, or a
 * local that holds one of those (`const m = pick(M)`; `m[x]`).
 */
function readsComputed(table: Table, source: string, reads: Reads, ownLine: number | null): boolean {
  const name = table.name
  if (!name) return false
  const holders = new Set([name, `${name}.zh`, `${name}.en`, `pick(${name})`, `localized(${name})`, `useMessages(${name})`])
  for (const match of source.matchAll(/(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*([^\n;]+)/g)) if (holders.has(match[2]!.trim())) holders.add(match[1]!)
  return [...holders].some((receiver) => readIn(reads.computed, receiver, ownLine))
}

/** Files that can read the table: where it is defined, and the files importing its name from there. */
function scopeOf(table: Table): string[] {
  const scope = [table.file]
  if (!table.name) return scope
  const base = table.file.replace(/^.*\//, '').replace(/\.tsx?$/, '')
  const importing = new RegExp(`import[^;]*\\b${table.name}\\b[^;]*from\\s+['"][^'"]*/${base}['"]`, 's')
  for (const file of files) if (file !== table.file && importing.test(text.get(file)!)) scope.push(file)
  return scope
}

/** Tables whose strings are handed to another function as one object, which reads them by name there. */
const PASSED_WHOLE: Record<string, string> = {
  'src/renderer/settings/ShortcutsPane.tsx:M': 'keyText(key, m) in shortcut-list.ts reads words.click and words.space from the object it is given'
}

describe('every message key is read', () => {
  it('finds the tables and the reads it relies on', () => {
    const [table] = tablesIn('a.ts', "const M = defineMessages({ zh: { a: '甲', 'b-c': () => 'x' }, en: { a: 'a', 'b-c': () => 'x' } })")
    expect(table).toMatchObject({ name: 'M', keys: [{ key: 'a' }, { key: 'b-c' }] })
    const source = "const m = pick(M)\nconst { d, e: f } = m\nm.a + m?.b + m['c'] + m[kind]\nconst X = defineMessages({ zh: { z: 'z' }, en: { z: 'z' } })"
    const reads = readsIn('a.ts', source)
    expect([...reads.names.keys()].sort()).toEqual(['a', 'b', 'c', 'd', 'e', 'zh'].filter((name) => name !== 'zh'))
    expect(readsComputed(table!, source, reads, table!.line)).toBe(true)
    expect(readsComputed(table!, 'M.a', readsIn('a.ts', 'M.a'), table!.line)).toBe(false)
    // Its own text does not count as a use; another table's does.
    const self = readsIn('a.ts', 'const M = defineMessages({ zh: { a: 1, b: M.zh.a }, en: {} })\nconst N = defineMessages({ zh: { c: M.zh.b }, en: {} })')
    expect([readIn(self.names, 'a', 1), readIn(self.names, 'b', 1)]).toEqual([false, true])
  })

  it('has no key that nothing reads', { timeout: 60_000 }, () => {
    const reads = new Map(files.map((path) => [path, readsIn(path, text.get(path)!)]))
    const dead: string[] = []
    for (const file of files) {
      for (const table of tablesIn(file, text.get(file)!)) {
        if (PASSED_WHOLE[`${rel(file)}:${table.name}`]) continue
        const scope = scopeOf(table)
        const ownLine = (path: string): number | null => (path === file ? table.line : null)
        // A table indexed by a computed key (pick(M)[kind]) is read as a whole.
        if (scope.some((path) => readsComputed(table, text.get(path)!, reads.get(path)!, ownLine(path)))) continue
        for (const { key, line } of table.keys) {
          if (!scope.some((path) => readIn(reads.get(path)!.names, key, ownLine(path)))) dead.push(`${rel(file)}:${line}: ${table.name ?? 'defineMessages'}.${key}`)
        }
      }
    }
    expect(dead, "message keys that no code reads as .key / ['key']: delete them from zh and en").toEqual([])
  })
})
