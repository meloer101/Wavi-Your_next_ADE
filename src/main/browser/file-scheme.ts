// The pure and filesystem parts of the read-only `wavi-file:` scheme (PRD F17 v1.296): address → relative path, the
// check that a file is still inside its worktree, and the Content-Type table. No Electron imports, so it is unit-tested;
// host.ts wires it to `session.protocol.handle`.
import { realpath, stat } from 'node:fs/promises'
import { extname, join, sep } from 'node:path'
import { FILE_SCHEME } from '@shared/browser'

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

export type FileLookup = { ok: true; file: string } | { ok: false; status: 403 | 404 }

/** The real file `path` names inside `root`: 403 when a symlink leads out of the root, 404 when it is missing or a directory. */
export async function lookupFile(root: string, path: string): Promise<FileLookup> {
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
    if (!(await stat(real)).isFile()) return { ok: false, status: 404 }
  } catch {
    return { ok: false, status: 404 }
  }
  return { ok: true, file: real }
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
  '.txt': 'text/plain; charset=utf-8'
}

export function mimeOf(path: string): string {
  return MIME[extname(path).toLowerCase()] ?? 'application/octet-stream'
}
