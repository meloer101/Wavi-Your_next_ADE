// Inputs and outputs of archive.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this test in
// both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/archive.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/ArchiveTests.swift. The git half
// (src/main/archive.ts, archive-ref.ts) is replayed by the archive scenarios of git-scenarios.json.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import type { Session } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/archive.json')

type ArchiveModule = typeof import('./archive')
let A: ArchiveModule
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  A = await import('./archive')
  ;({ setLang } = await import('./i18n'))
})

function inLang<T>(lang: Lang, fn: () => T): T {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })

const IDS = [
  'a1',
  'mi0abc-3f2k',
  '../heads/main',
  '',
  '.x',
  '-x',
  'x.',
  'x.lock',
  'a..b',
  'a.b_c-D9',
  'a/b',
  'a b',
  `a${'b'.repeat(80)}`,
  `a${'b'.repeat(81)}`,
  'é',
  'x\n'
]

const NEW_IDS: { now: number; random: number }[] = [
  { now: 1_760_000_000_000, random: 0.5 },
  { now: 0, random: 0 },
  { now: 1, random: 0.999999999 },
  { now: 1_765_324_800_000, random: 0.123456 },
  { now: 35, random: 1 / 0xffffff }
]

const STATUSES: { sessions: Session['status'][]; isMain: boolean }[] = [
  { sessions: ['idle', 'exited'], isMain: false },
  { sessions: ['done_unread'], isMain: false },
  { sessions: ['running'], isMain: false },
  { sessions: ['error', 'needs_you'], isMain: false },
  { sessions: [], isMain: true },
  { sessions: ['running'], isMain: true },
  { sessions: [], isMain: false }
]

const SESSIONS = [
  { id: 's1', worktreeId: 'w1' },
  { id: 's2', worktreeId: 'w2' },
  { id: 's3', worktreeId: 'w1b' },
  { id: 's4', worktreeId: 'w1' }
]
const STOPS: string[][] = [['w1', 'w1b'], ['missing'], [], ['w2', 'w2']]

const MINUTE = 60_000
const AGES: { at: number; now: number }[] = [
  { at: 0, now: 0 },
  { at: 0, now: 30_000 },
  { at: 0, now: MINUTE - 1 },
  { at: 0, now: MINUTE },
  { at: 0, now: 5 * MINUTE },
  { at: 0, now: 59 * MINUTE + 59_999 },
  { at: 0, now: 60 * MINUTE },
  { at: 0, now: 3 * 60 * MINUTE },
  { at: 0, now: 24 * 60 * MINUTE - 1 },
  { at: 0, now: 24 * 60 * MINUTE },
  { at: 0, now: 2 * 24 * 60 * MINUTE },
  { at: 0, now: 400 * 24 * 60 * MINUTE },
  { at: 10_000, now: 0 },
  { at: 1_765_324_800_000, now: 1_765_324_800_000 + 90 * MINUTE }
]

function compute() {
  return {
    archiveRefName: IDS.map((id) => ({ id, out: A.archiveRefName(id) })),
    newArchiveId: NEW_IDS.map((c) => ({ ...c, out: A.newArchiveId(c.now, c.random) })),
    archiveBlocker: STATUSES.map((c) => ({ ...c, ...both(() => A.archiveBlocker(c.sessions.map((status) => ({ status })), c.isMain)) })),
    sessionIdsToStop: STOPS.map((worktreeIds) => ({ sessions: SESSIONS, worktreeIds, out: A.sessionIdsToStop(SESSIONS, worktreeIds) })),
    shouldRunArchiveScript: (['approved', 'declined', 'none'] as const).map((approval) => ({ approval, out: A.shouldRunArchiveScript(approval) })),
    archivedAgo: AGES.map((c) => ({ ...c, ...both(() => A.archivedAgo(c.at, c.now)) }))
  }
}

describe('archive vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/archive.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
