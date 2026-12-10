// Inputs and outputs of files.ts (pictures a GUI message carried inline kept as files, and which dropped files come
// from macOS's per-drag folder), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5). Real files in a temporary folder; the vectors hold paths relative to it.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/files.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviCoreTests/AttachmentFilesTests.swift, which builds the same folders.
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, symlinkSync, truncateSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'

vi.mock('electron', () => ({ app: { getPath: () => tmpdir() }, ipcMain: { handle: () => {} } }))

const { dragTempFile, keepInlineImage } = await import('./files')

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/files.json')

const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-files-vectors-')))
afterAll(() => rmSync(base, { recursive: true, force: true }))

// [mediaType, base64 data]
const IMAGES: Array<[string, string]> = [
  ['image/png', 'iVBORw0KGgo='],
  ['image/jpeg', '/9j/4AAQSkZJRg=='],
  ['image/gif', 'R0lGODlhAQABAAAAACw='],
  ['image/webp', 'UklGRhIAAABXRUJQ'],
  ['image/png', 'iVBORw0KGgo='],
  ['image/svg+xml', 'PHN2Zz4='],
  ['image/PNG', 'iVBORw0KGgo='],
  ['image/png', ''],
  ['image/png', '-_-_'],
  ['image/png', 'iVBO Rw0K\nGgo='],
  ['image/png', 'ab=cd'],
  ['image/png', 'abcde'],
  ['image/png', '==='],
  ['image/png', '中文😀'],
  ['', 'iVBORw0KGgo=']
]

// The folder built under the temp folder: [path, what is there]
type Entry = { path: string; file?: number; dir?: true; link?: string }
const TREE: Entry[] = [
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/shot.png', file: 4 },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/folder', dir: true },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/huge.png', file: 50 * 1024 * 1024 + 1 },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/limit.png', file: 50 * 1024 * 1024 },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/link.png', link: 'shot.png' },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/out.png', link: '../../elsewhere/c.png' },
  { path: 'TemporaryItems/NSIRD_screencaptureui_abc/中文 名.png', file: 1 },
  { path: 'TemporaryItems/NSIRD_/bare.png', file: 1 },
  { path: 'TemporaryItems/nsird_lower/a.png', file: 1 },
  { path: 'TemporaryItems/Other/b.png', file: 1 },
  { path: 'TemporaryItems/top.png', file: 1 },
  { path: 'TemporaryItems/NSIRD_x/deep/er/d.png', file: 1 },
  { path: 'elsewhere/c.png', file: 1 },
  { path: 'elsewhere/in-link', link: '../TemporaryItems/NSIRD_screencaptureui_abc/shot.png' }
]

function build(root: string): void {
  for (const entry of TREE) {
    const path = join(root, entry.path)
    mkdirSync(join(path, '..'), { recursive: true })
    if (entry.dir) mkdirSync(path, { recursive: true })
    else if (entry.link) symlinkSync(entry.link, path)
    else {
      writeFileSync(path, '')
      truncateSync(path, entry.file)
    }
  }
}

// Paths asked about: relative ones are below the temp folder (written `<temp>/…`), others as they are.
const ASKED: string[] = [
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/shot.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/folder',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/huge.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/limit.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/link.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/out.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/中文 名.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/missing.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/../NSIRD_screencaptureui_abc/shot.png',
  '<temp>/TemporaryItems/NSIRD_/bare.png',
  '<temp>/TemporaryItems/nsird_lower/a.png',
  '<temp>/TemporaryItems/Other/b.png',
  '<temp>/TemporaryItems/top.png',
  '<temp>/TemporaryItems/NSIRD_x/deep/er/d.png',
  '<temp>/elsewhere/c.png',
  '<temp>/elsewhere/in-link',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/shot.png/',
  'TemporaryItems/NSIRD_screencaptureui_abc/shot.png',
  '<temp>/TemporaryItems/NSIRD_screencaptureui_abc/shot\u0000.png',
  `/${'a'.repeat(4096)}`,
  `/${'a'.repeat(4095)}`,
  ''
]

async function compute() {
  const kept = join(base, 'kept')
  const images = IMAGES.map(([mediaType, data]) => {
    const path = keepInlineImage({ mediaType, data }, kept)
    return { mediaType, data, name: path && path.slice(kept.length + 1), bytes: path && readFileSync(path).toString('hex') }
  })
  const leftovers = readdirSync(kept).sort()
  const temp = join(base, 'temp')
  build(temp)
  const drags = []
  for (const asked of ASKED) {
    const out = await dragTempFile(asked.replace('<temp>', temp), temp)
    drags.push({ path: asked, out: out && out.replace(temp, '<temp>') })
  }
  return { images, leftovers, tree: TREE, drags }
}

describe('files vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/files.json is what the TS computes', async () => {
    const now = JSON.stringify(await compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
