// 标注 (PRD F17 v1.297), main's side: what is under a point of the page (through the v1.295 debugger session) and the
// numbered screenshot written to /private/tmp/wavi-shots/<session>/. No Electron runtime import: the host lends the page
// through `AgentHost`, so this runs under Vitest with a fake one. Everything the page says is untrusted text: cut and
// stripped of control characters before it leaves here.
import { readdir, unlink, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { cleanPageText as cleanText, MAX_ANNOTATED_PNG_BYTES, type AnnotateElement } from '@shared/browser'
import { privateDir, SHOTS_ROOT, type AgentHost } from './agent'
import { AgentError } from './cdp'

const MAX_TEXT = 80
const MAX_SOURCE = 200
const MAX_SEGMENT = 60
/** A hover question the page answers in this long, or not at all (the page stays parked meanwhile). */
const QUERY_TIMEOUT_MS = 2_000
/** The newest annotated screenshots kept per session. */
export const KEEP_SHOTS = 50

/** What the page script reports for one level of the element's ancestry (the element first). */
export interface Level {
  tag: string
  id: string
  classes: string[]
  /** 1-based position among the siblings with this tag, and how many there are. */
  nth: number
  same: number
}

const IDENT = /^[A-Za-z_-][\w-]*$/
const escapeIdent = (value: string): string => value.replace(/[^\w-]/g, (c) => `\\${c}`)

/** `#id`, else `tag.c1.c2:nth-of-type(n)` per level up to the first level with an id, joined by ` > ` (root first). */
export function buildSelector(chain: readonly Level[]): string {
  const parts: string[] = []
  for (const level of chain.slice(0, 4)) {
    const tag = cleanText(level.tag, 30).toLowerCase().replace(/[^a-z0-9-]/g, '')
    if (!tag) break
    if (level.id) {
      parts.unshift(`#${escapeIdent(cleanText(level.id, MAX_SEGMENT))}`)
      break
    }
    const classes = level.classes.filter((c) => IDENT.test(c) && c.length <= MAX_SEGMENT).slice(0, 2)
    parts.unshift(`${tag}${classes.map((c) => `.${c}`).join('')}${level.same > 1 ? `:nth-of-type(${level.nth})` : ''}`)
  }
  return parts.join(' > ')
}

/** `tag.class` of the element itself: its first class, else `tag#id`, else `tag`. */
export function buildLabel(level: Level): string {
  const tag = cleanText(level.tag, 30).toLowerCase().replace(/[^a-z0-9-]/g, '') || 'element'
  const cls = level.classes.find((c) => IDENT.test(c) && c.length <= MAX_SEGMENT)
  if (cls) return `${tag}.${cls}`
  return level.id ? `${tag}#${escapeIdent(cleanText(level.id, MAX_SEGMENT))}` : tag
}

/** The page script's report: ancestry, text, and React's component (name and where its element was written), when it exposes them. */
export interface PageFacts {
  chain: Level[]
  text: string
  component: string
  file: string
  line: number
}

/** A file name from the page's source map, relative to the worktree when inside it. */
export function sourceOf(file: string, line: number, worktree: string): string | null {
  if (!file) return null
  const root = worktree.endsWith('/') ? worktree : `${worktree}/`
  const shown = file.startsWith(root) ? file.slice(root.length) : file
  const clean = cleanText(shown, MAX_SOURCE)
  if (!clean) return null
  return Number.isInteger(line) && line > 0 ? `${clean}:${line}` : clean
}

/** Border box of a CDP `border` quad (8 numbers), rounded to whole CSS px; null for an empty or malformed one. */
export function boxOf(quad: unknown): AnnotateElement['box'] | null {
  if (!Array.isArray(quad) || quad.length < 8 || !quad.slice(0, 8).every((n) => typeof n === 'number' && Number.isFinite(n))) return null
  const xs = [quad[0], quad[2], quad[4], quad[6]] as number[]
  const ys = [quad[1], quad[3], quad[5], quad[7]] as number[]
  const x = Math.min(...xs)
  const y = Math.min(...ys)
  const width = Math.round(Math.max(...xs) - x)
  const height = Math.round(Math.max(...ys) - y)
  return width > 0 && height > 0 ? { x: Math.round(x), y: Math.round(y), width, height } : null
}

/** Runs on the element (`this`) in the page: facts only, the cutting is done on this side. A string, so no bundler rewrites it. */
export const PAGE_SCRIPT = `function () {
  const el = this
  const chain = []
  for (let node = el; node && node.nodeType === 1 && chain.length < 4; node = node.parentElement) {
    let nth = 0
    let same = 0
    const parent = node.parentElement
    if (parent) {
      for (const sibling of parent.children) {
        if (sibling.tagName === node.tagName) {
          same++
          if (sibling === node) nth = same
        }
      }
    }
    const raw = typeof node.className === 'string' ? node.className : ''
    chain.push({ tag: String(node.tagName).slice(0, 30), id: typeof node.id === 'string' ? node.id.slice(0, 60) : '', classes: raw.split(/\\s+/).filter(Boolean).slice(0, 4).map((c) => c.slice(0, 60)), nth, same })
    if (node.id) break
  }
  let text = ''
  try {
    // innerText lays the whole subtree out: only for an element no bigger than the viewport.
    const box = el.getBoundingClientRect()
    const small = box.width <= innerWidth && box.height <= innerHeight
    text = String((small ? el.innerText : '') || el.textContent || '').slice(0, 400)
  } catch (e) {}
  let component = ''
  let file = ''
  let line = 0
  try {
    const key = Object.keys(el).find((k) => k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$'))
    if (key) {
      const host = el[key]
      let fiber = host
      while (fiber && !(typeof fiber.type === 'function' || (fiber.type && typeof fiber.type === 'object' && (fiber.type.displayName || fiber.type.render)))) fiber = fiber.return
      if (fiber) {
        const type = fiber.type
        component = String(type.displayName || type.name || (type.render && (type.render.displayName || type.render.name)) || '')
        const source = host._debugSource || fiber._debugSource
        if (source) { file = String(source.fileName || ''); line = Number(source.lineNumber) || 0 }
      }
    }
  } catch (e) {}
  return { chain, text, component, file, line }
}`

interface Located {
  backendNodeId?: number
}
interface BoxModel {
  model?: { border?: number[] }
}
interface Resolved {
  object?: { objectId?: string }
}
interface Called {
  result?: { value?: unknown }
  exceptionDetails?: unknown
}

const asFacts = (value: unknown): PageFacts | null => {
  if (typeof value !== 'object' || value === null) return null
  const v = value as Record<string, unknown>
  if (!Array.isArray(v.chain) || v.chain.length === 0) return null
  const chain: Level[] = []
  for (const raw of v.chain.slice(0, 4)) {
    if (typeof raw !== 'object' || raw === null) return null
    const l = raw as Record<string, unknown>
    chain.push({
      tag: typeof l.tag === 'string' ? l.tag : '',
      id: typeof l.id === 'string' ? l.id : '',
      classes: Array.isArray(l.classes) ? l.classes.filter((c): c is string => typeof c === 'string') : [],
      nth: typeof l.nth === 'number' ? l.nth : 0,
      same: typeof l.same === 'number' ? l.same : 0
    })
  }
  return {
    chain,
    text: typeof v.text === 'string' ? v.text : '',
    component: typeof v.component === 'string' ? v.component : '',
    file: typeof v.file === 'string' ? v.file : '',
    line: typeof v.line === 'number' ? v.line : 0
  }
}

/** The element under (x, y) of the worktree's page; null when there is none (or no page). The page is parked while this runs. */
export async function elementAt(host: AgentHost, worktree: string, x: number, y: number): Promise<AnnotateElement | null> {
  const page = host.page(worktree)
  if (!page) return null
  await page.cdp.ready()
  const release = await page.park()
  try {
    const { cdp } = page
    const found = await cdp.send<Located>('DOM.getNodeForLocation', { x: Math.round(x), y: Math.round(y), includeUserAgentShadowDOM: false, ignorePointerEventsNone: true }, QUERY_TIMEOUT_MS)
    if (found.backendNodeId === undefined) return null
    const box = boxOf((await cdp.send<BoxModel>('DOM.getBoxModel', { backendNodeId: found.backendNodeId }, QUERY_TIMEOUT_MS)).model?.border)
    if (!box) return null
    const resolved = await cdp.send<Resolved>('DOM.resolveNode', { backendNodeId: found.backendNodeId }, QUERY_TIMEOUT_MS)
    const objectId = resolved.object?.objectId
    if (!objectId) return null
    try {
      const called = await cdp.send<Called>('Runtime.callFunctionOn', { objectId, functionDeclaration: PAGE_SCRIPT, returnByValue: true, silent: true }, QUERY_TIMEOUT_MS)
      const facts = called.exceptionDetails ? null : asFacts(called.result?.value)
      if (!facts) return null
      const self = facts.chain[0]!
      return {
        selector: buildSelector(facts.chain),
        label: buildLabel(self),
        box,
        text: cleanText(facts.text, MAX_TEXT),
        component: facts.component ? cleanText(facts.component, MAX_SEGMENT) || null : null,
        source: facts.component ? sourceOf(facts.file, facts.line, worktree) : null
      }
    } finally {
      cdp.send('Runtime.releaseObject', { objectId }).catch(() => {})
    }
  } finally {
    release()
  }
}

const PNG_MAGIC = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

/** `png` is a PNG of at most MAX_ANNOTATED_PNG_BYTES; throws otherwise. */
export function parsePng(value: unknown): Buffer {
  if (!(value instanceof Uint8Array)) throw new Error('invalid image')
  if (value.byteLength === 0 || value.byteLength > MAX_ANNOTATED_PNG_BYTES) throw new Error('invalid image size')
  if (!PNG_MAGIC.every((byte, i) => value[i] === byte)) throw new Error('not a PNG')
  return Buffer.from(value.buffer, value.byteOffset, value.byteLength)
}

/**
 * Writes the numbered screenshot to the session's folder (0700, like `wavi browser screenshot`); the path. A name that
 * exists is never overwritten, and only the newest KEEP_SHOTS annotated screenshots stay (other files are not touched).
 */
export async function saveAnnotated(sessionId: string, png: Buffer, now: Date = new Date(), root: string = SHOTS_ROOT): Promise<string> {
  const dir = join(root, sessionId)
  try {
    await privateDir(root)
    await privateDir(dir)
  } catch (error) {
    throw error instanceof AgentError ? new Error(error.message) : error
  }
  const stamp = now.toISOString().replace(/[:.]/g, '-')
  for (let attempt = 0; ; attempt++) {
    const path = join(dir, `${stamp}${attempt ? `-${attempt}` : ''}-annotated.png`)
    try {
      await writeFile(path, png, { mode: 0o600, flag: 'wx' })
      await pruneAnnotated(dir)
      return path
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'EEXIST' || attempt >= 5) throw error
    }
  }
}

async function pruneAnnotated(dir: string): Promise<void> {
  const names = (await readdir(dir)).filter((name) => name.endsWith('-annotated.png')).sort()
  for (const name of names.slice(0, Math.max(0, names.length - KEEP_SHOTS))) await unlink(join(dir, name)).catch(() => {})
}
