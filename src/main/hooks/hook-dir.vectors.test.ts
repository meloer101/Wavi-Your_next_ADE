// Which hook directories hook-dir.ts `sweepStaleHookDirs` removes, for the native app's Swift port to replay (PRD §6.21:
// the TS implementation is the behaviour reference until N5). Three temporary roots stand in for `<userData>/hooks`, the
// legacy `$TMPDIR` and `/tmp`; names use `{uid}` for this user's uid. Modification times are set, so `now` decides
// which are fresh; liveness is a stub that answers for the names in `live` (the real socket probe is tested in Swift).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/hook-dir.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviCoreTests/HookInfraTests.swift.
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { sweepStaleHookDirs, userUid } from './hook-dir'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-dir.json')

type Root = 'profile' | 'legacy' | 'fallback'
type Entry = { root: Root; name: string; kind: 'dir' | 'file' | 'link'; old: boolean }

/** Epoch seconds of an old and a fresh directory; `now` is 5 s after the fresh one. */
const OLD_S = 1_700_000_000
const FRESH_S = 1_700_100_000
const NOW = FRESH_S * 1000 + 5000

const ENTRIES: Entry[] = [
  { root: 'profile', name: '123', kind: 'dir', old: true },
  { root: 'profile', name: '4567', kind: 'dir', old: false },
  { root: 'profile', name: '89', kind: 'dir', old: true },
  { root: 'profile', name: 'keep', kind: 'dir', old: true },
  { root: 'profile', name: '12a', kind: 'dir', old: true },
  { root: 'profile', name: '٣', kind: 'dir', old: true },
  { root: 'profile', name: '42', kind: 'file', old: true },
  { root: 'profile', name: '77', kind: 'link', old: true },
  { root: 'profile', name: '1000', kind: 'dir', old: true },
  { root: 'legacy', name: 'tr-hooks-abcXYZ09', kind: 'dir', old: true },
  { root: 'legacy', name: 'tr-hooks-', kind: 'dir', old: true },
  { root: 'legacy', name: 'tr-hooks-a_b', kind: 'dir', old: true },
  { root: 'legacy', name: 'tr-hooks-live', kind: 'dir', old: true },
  { root: 'legacy', name: 'other', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-deadbeef', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-CAFEBABE', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-deadbee', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-0123456789', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}1-deadbeef', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-0-deadbeef', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-ptyh-0123456789ab', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-ptyd-0123456789ab', kind: 'dir', old: true },
  { root: 'fallback', name: 'tr-{uid}-cafef00d', kind: 'dir', old: false }
]
const LIVE = ['89', 'tr-hooks-live']
const KEEP = { root: 'profile' as Root, name: 'keep' }

function compute(base: string) {
  const uid = userUid()
  const roots: Record<Root, string> = { profile: join(base, 'profile', 'hooks'), legacy: join(base, 'legacy'), fallback: join(base, 'fallback') }
  for (const dir of Object.values(roots)) mkdirSync(dir, { recursive: true })
  const named = (name: string): string => name.replaceAll('{uid}', String(uid))
  for (const entry of ENTRIES) {
    const path = join(roots[entry.root], named(entry.name))
    if (entry.kind === 'dir') mkdirSync(path)
    if (entry.kind === 'file') writeFileSync(path, '')
    if (entry.kind === 'link') symlinkSync(base, path)
    const s = entry.old ? OLD_S : FRESH_S
    if (entry.kind !== 'link') utimesSync(path, s, s)
  }
  const back = (path: string): string => {
    const root = (Object.keys(roots) as Root[]).find((r) => path.startsWith(roots[r] + '/')) as Root
    return `${root}/${path.slice(roots[root].length + 1).replaceAll(`tr-${uid}`, 'tr-{uid}')}`
  }
  return sweepStaleHookDirs({
    userData: join(base, 'profile'),
    keep: join(roots[KEEP.root], KEEP.name),
    uid,
    legacyRoot: roots.legacy,
    fallbackRoot: roots.fallback,
    now: NOW,
    isLive: async (socket) => LIVE.some((name) => socket.endsWith(`/${name}/hook.sock`))
  }).then((removed) => removed.map(back))
}

describe('hook-dir vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/hook-dir.json is what the TS computes', async () => {
    const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-hook-dir-vectors-')))
    try {
      const removed = await compute(base)
      const now = JSON.stringify({ entries: ENTRIES, live: LIVE, keep: KEEP, now: NOW, oldS: OLD_S, freshS: FRESH_S, removed }, null, 2) + '\n'
      if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
      expect(readFileSync(FILE, 'utf8')).toBe(now)
    } finally {
      rmSync(base, { recursive: true, force: true })
    }
  })
})
