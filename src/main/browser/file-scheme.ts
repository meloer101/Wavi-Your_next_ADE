// The pure and filesystem parts of the read-only `wavi-file:` scheme (PRD F17 v1.300): address → relative path, the
// check that a file is still inside its worktree, and the Content-Type table. No Electron imports, so it is unit-tested;
// host.ts wires it to `session.protocol.handle`.
import { realpath as realpathCallback } from 'node:fs'
import { stat } from 'node:fs/promises'
import { extname, join, sep } from 'node:path'
import { promisify } from 'node:util'
import { FILE_SCHEME } from '@shared/browser'

// The OS's own spelling of a path (on APFS the case on disk), so the inside-the-root comparison is not fooled by case.
const realpath = promisify(realpathCallback.native)

export interface FileAddress {
  /** The worktree id (`worktreeKey`). */
  id: string
  /** POSIX path relative to the worktree, decoded; '' for the root. */
  path: string
}

/** `wavi-file://<id>/<path>` → its parts; null when it is not one or a segment is `..`, holds a `/`, a `\` or a NUL. */
export function parseFileAddress(url: string): FileAddress | null {
  let parsed: URL
  try {
    parsed = new URL(url)
  } catch {
    return null
  }
  if (parsed.protocol !== `${FILE_SCHEME}:` || !/^[0-9a-f]{16}$/.test(parsed.hostname)) return null
  const segments: string[] = []
  for (const raw of parsed.pathname.split('/')) {
    if (raw === '') continue
    let segment: string
    try {
      segment = decodeURIComponent(raw)
    } catch {
      return null
    }
    if (segment === '..' || segment === '.' || /[/\\\0]/.test(segment)) return null
    segments.push(segment)
  }
  return { id: parsed.hostname, path: segments.join('/') }
}

/** Whether `target` is `root` or below it; both are real (symlink-free) absolute paths. */
export function isInside(root: string, target: string): boolean {
  return target === root || target.startsWith(root.endsWith(sep) ? root : root + sep)
}

export type FileLookup = { ok: true; file: string; size: number } | { ok: false; status: 403 | 404 }

/**
 * The real file `path` names inside `root`: 403 when a symlink leads out of the root, 404 when it is missing, a directory
 * or a dotfile (a segment starting with `.`: `.env`, `.git/config`).
 */
export async function lookupFile(root: string, path: string): Promise<FileLookup> {
  if (path.split('/').some((segment) => segment.startsWith('.'))) return { ok: false, status: 404 }
  let realRoot: string
  let real: string
  try {
    realRoot = await realpath(root)
  } catch {
    return { ok: false, status: 404 }
  }
  try {
    real = await realpath(join(realRoot, ...path.split('/')))
  } catch {
    return { ok: false, status: 404 }
  }
  if (!isInside(realRoot, real)) return { ok: false, status: 403 }
  try {
    const info = await stat(real)
    if (!info.isFile()) return { ok: false, status: 404 }
    return { ok: true, file: real, size: info.size }
  } catch {
    return { ok: false, status: 404 }
  }
}

const MIME: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.htm': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.woff2': 'font/woff2',
  '.txt': 'text/plain; charset=utf-8',
  '.wasm': 'application/wasm',
  '.ico': 'image/x-icon',
  '.avif': 'image/avif',
  '.mp4': 'video/mp4',
  '.webm': 'video/webm',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.woff': 'font/woff',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.xml': 'application/xml; charset=utf-8',
  '.map': 'application/json; charset=utf-8',
  '.pdf': 'application/pdf',
  '.csv': 'text/csv; charset=utf-8'
}

export function mimeOf(path: string): string {
  return MIME[extname(path).toLowerCase()] ?? 'application/octet-stream'
}

export interface ByteRange {
  start: number
  /** Inclusive. */
  end: number
}

/**
 * A request's `Range` header against a file of `size` bytes: null for none (or one we do not understand: serve it
 * whole), 'unsatisfiable' for a range outside the file (416). One range only; `a-b`, `a-` and the suffix `-n`.
 */
export function parseRange(header: string | null, size: number): ByteRange | 'unsatisfiable' | null {
  if (!header) return null
  const m = /^bytes=(\d*)-(\d*)$/.exec(header.trim())
  if (!m || (m[1] === '' && m[2] === '')) return null
  if (m[1] === '') {
    const n = Number(m[2])
    return n === 0 || size === 0 ? 'unsatisfiable' : { start: Math.max(0, size - n), end: size - 1 }
  }
  const start = Number(m[1])
  const end = m[2] === '' ? size - 1 : Math.min(Number(m[2]), size - 1)
  if (start >= size || end < start) return 'unsatisfiable'
  return { start, end }
}

/**
 * Who may load a `wavi-file:` address. Electron passes neither `Sec-Fetch-*`, `Referer` nor `Origin` to the protocol
 * handler (measured: only `accept` and `user-agent`), so the check runs in `webRequest.onBeforeRequest`, which names the
 * request's type and its requesting frame. A top-level navigation (address bar, link, 文件 view) is allowed; anything
 * else (script, stylesheet, image, fetch, frame …) only from a page of the same worktree's own `wavi-file:` origin.
 * `initiatorUrl` is the requesting frame's URL, for a frame request its parent's.
 */
export function fileRequestAllowed(request: { resourceType: string; url: string }, initiatorUrl: string | undefined): boolean {
  if (request.resourceType === 'mainFrame') return true
  const target = parseFileAddress(request.url)
  const initiator = initiatorUrl ? parseFileAddress(initiatorUrl) : null
  return target !== null && initiator !== null && initiator.id === target.id
}
