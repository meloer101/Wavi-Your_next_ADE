import { mkdir, mkdtemp, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { fileUrl } from '@shared/browser'
import { isInside, lookupFile, mimeOf, parseFileAddress } from './file-scheme'

const ID = '0123456789abcdef'

describe('parseFileAddress', () => {
  it('reads the id and the decoded relative path', () => {
    expect(parseFileAddress(`wavi-file://${ID}/site/index.html`)).toEqual({ id: ID, path: 'site/index.html' })
    expect(parseFileAddress(`wavi-file://${ID}/`)).toEqual({ id: ID, path: '' })
    expect(parseFileAddress(`wavi-file://${ID}/a%20b/%C3%BC.html?x=1#y`)).toEqual({ id: ID, path: 'a b/ü.html' })
  })

  it('round-trips with fileUrl', () => {
    for (const path of ['a.html', 'a b/ü#?.html', 'deep/er/x y.css']) expect(parseFileAddress(fileUrl(ID, path))).toEqual({ id: ID, path })
  })

  it('refuses other schemes, bad ids and hosts', () => {
    expect(parseFileAddress('https://example.com/a')).toBeNull()
    expect(parseFileAddress('wavi-file://short/a')).toBeNull()
    expect(parseFileAddress(`wavi-file://${ID}.evil.com/a`)).toBeNull()
    expect(parseFileAddress('nonsense')).toBeNull()
  })

  it('never yields a path that climbs: `..` is resolved away or refused, encoded or not', () => {
    // The URL parser itself drops dot segments (also `%2e%2e`), so these stay below the root...
    expect(parseFileAddress(`wavi-file://${ID}/../secret`)).toEqual({ id: ID, path: 'secret' })
    expect(parseFileAddress(`wavi-file://${ID}/a/%2e%2e/%2E%2E/secret`)).toEqual({ id: ID, path: 'secret' })
    // ...and anything that survives parsing as a separator or a double encoding is refused.
    expect(parseFileAddress(`wavi-file://${ID}/a%2f..%2fsecret`)).toBeNull()
    expect(parseFileAddress(`wavi-file://${ID}/a%5c..%5csecret`)).toBeNull()
    expect(parseFileAddress(`wavi-file://${ID}/%2500`)).toEqual({ id: ID, path: '%00' })
    expect(parseFileAddress(`wavi-file://${ID}/a%00b`)).toBeNull()
    expect(parseFileAddress(`wavi-file://${ID}/%E0%A4%A`)).toBeNull()
  })
})

describe('isInside', () => {
  it('compares whole path segments', () => {
    expect(isInside('/w/tree', '/w/tree')).toBe(true)
    expect(isInside('/w/tree', '/w/tree/a/b')).toBe(true)
    expect(isInside('/w/tree', '/w/tree-other/a')).toBe(false)
    expect(isInside('/w/tree', '/w')).toBe(false)
    expect(isInside('/', '/etc')).toBe(true)
  })
})

describe('lookupFile', () => {
  let base = ''
  let root = ''
  beforeEach(async () => {
    base = await realpath(await mkdtemp(join(tmpdir(), 'wavi-file-')))
    root = join(base, 'tree')
    await mkdir(join(root, 'site'), { recursive: true })
    await writeFile(join(root, 'site', 'index.html'), '<p>hi</p>')
    await writeFile(join(base, 'secret.txt'), 'secret')
    await mkdir(join(base, 'outside'))
    await writeFile(join(base, 'outside', 'x.html'), 'x')
    await symlink(join(base, 'secret.txt'), join(root, 'site', 'leak.txt'))
    await symlink(join(base, 'outside'), join(root, 'site', 'dir-leak'))
    await symlink(join(root, 'site', 'index.html'), join(root, 'site', 'alias.html'))
  })
  afterEach(() => rm(base, { recursive: true, force: true }))

  it('finds a file of the worktree, also through a symlink that stays inside', async () => {
    expect(await lookupFile(root, 'site/index.html')).toEqual({ ok: true, file: join(root, 'site', 'index.html') })
    expect(await lookupFile(root, 'site/alias.html')).toEqual({ ok: true, file: join(root, 'site', 'index.html') })
  })

  it('refuses a symlink that leads out of the worktree (file or directory)', async () => {
    expect(await lookupFile(root, 'site/leak.txt')).toEqual({ ok: false, status: 403 })
    expect(await lookupFile(root, 'site/dir-leak/x.html')).toEqual({ ok: false, status: 403 })
  })

  it('answers 404 for a missing path, a directory and the root (no listings)', async () => {
    expect(await lookupFile(root, 'site/none.html')).toEqual({ ok: false, status: 404 })
    expect(await lookupFile(root, 'site')).toEqual({ ok: false, status: 404 })
    expect(await lookupFile(root, '')).toEqual({ ok: false, status: 404 })
    expect(await lookupFile(join(base, 'gone'), 'a.html')).toEqual({ ok: false, status: 404 })
  })

  it('works when the worktree path itself is a symlink', async () => {
    const link = join(base, 'link')
    await symlink(root, link)
    expect((await lookupFile(link, 'site/index.html')).ok).toBe(true)
  })
})

describe('mimeOf', () => {
  it('maps the extensions pages use and defaults to octet-stream', () => {
    const table: Record<string, string> = {
      'a.html': 'text/html; charset=utf-8',
      'a.HTM': 'text/html; charset=utf-8',
      'a.css': 'text/css; charset=utf-8',
      'a.js': 'text/javascript; charset=utf-8',
      'a.mjs': 'text/javascript; charset=utf-8',
      'a.json': 'application/json; charset=utf-8',
      'a.svg': 'image/svg+xml',
      'a.png': 'image/png',
      'a.jpg': 'image/jpeg',
      'a.jpeg': 'image/jpeg',
      'a.gif': 'image/gif',
      'a.webp': 'image/webp',
      'a.woff2': 'font/woff2',
      'a.txt': 'text/plain; charset=utf-8',
      'a.bin': 'application/octet-stream',
      noext: 'application/octet-stream'
    }
    for (const [name, type] of Object.entries(table)) expect(mimeOf(name)).toBe(type)
  })
})
