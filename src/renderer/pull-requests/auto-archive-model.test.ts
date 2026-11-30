import { describe, expect, it } from 'vitest'
import type { GitButtonState } from '@shared/git-button'
import { AUTO_ARCHIVE, autoArchiveCall, createAutoArchiver, atArchive as standsAtArchive, type AutoArchiveView } from './auto-archive-model'

const view = (over: Partial<AutoArchiveView> = {}): AutoArchiveView => ({
  on: true,
  present: true,
  isMain: false,
  sessions: [{ status: 'idle' }],
  running: false,
  ...over
})
const button = (id: string, blocker: string | null = null, checking = false) => ({ primary: { id, blocker }, checking }) as unknown as GitButtonState
const atArchive = button('archive')
const atExits = button('merge')

/** An archiver over fake deps; `tick` runs the pending timers that are due, `flush` the promise callbacks. */
function harness(over: { view?: () => AutoArchiveView; chain?: () => GitButtonState | null } = {}) {
  let now = 1_000
  let current = view()
  const archived: string[] = []
  const said: string[] = []
  const timers: Array<{ at: number; run: () => void; live: boolean }> = []
  let reads = 0
  const archiver = createAutoArchiver({
    view: over.view ?? (() => current),
    readState: async () => {
      reads++
      return over.chain ? over.chain() : atArchive
    },
    archive: async (worktree) => {
      archived.push(worktree)
      return { ok: true }
    },
    say: (_w, text) => said.push(text),
    now: () => now,
    later: (run, ms) => {
      const timer = { at: now + ms, run, live: true }
      timers.push(timer)
      return () => (timer.live = false)
    }
  })
  const flush = () => new Promise((r) => setTimeout(r, 0))
  return {
    archiver,
    archived,
    said,
    reads: () => reads,
    flush,
    set: (next: Partial<AutoArchiveView>) => (current = view({ ...current, ...next })),
    async advance(ms: number) {
      now += ms
      for (const t of timers.splice(0)) {
        if (t.live && t.at <= now) t.run()
        else if (t.live) timers.push(t)
      }
      await flush()
    }
  }
}

describe('autoArchiveCall', () => {
  it('archives straight away, never while a session runs or waits or a git step runs, never the main checkout', () => {
    expect(autoArchiveCall(view())).toEqual({ kind: 'read' })
    expect(autoArchiveCall(view({ sessions: [{ status: 'running' }] }))).toEqual({ kind: 'wait' })
    expect(autoArchiveCall(view({ sessions: [{ status: 'needs_you' }] }))).toEqual({ kind: 'wait' })
    expect(autoArchiveCall(view({ running: true }))).toEqual({ kind: 'wait' })
    expect(autoArchiveCall(view({ on: null }))).toEqual({ kind: 'wait' })
    expect(autoArchiveCall(view({ isMain: true }))).toEqual({ kind: 'drop' })
    expect(autoArchiveCall(view({ on: false }))).toEqual({ kind: 'drop' })
    expect(autoArchiveCall(view({ present: false }))).toEqual({ kind: 'drop' })
  })

  it('stands at 归档 only when that is the button’s step and it can run', () => {
    expect(standsAtArchive(atArchive)).toBe(true)
    expect(standsAtArchive(atExits)).toBe(false)
    expect(standsAtArchive(button('archive', '会话还在运行，先停下来再归档'))).toBe(false)
    expect(standsAtArchive(null)).toBe(false)
  })
})

describe('createAutoArchiver · path ③', () => {
  it('archives once when the PR it saw open is merged', async () => {
    const h = harness()
    h.archiver.pr('/wt', { number: 7, state: 'open' })
    await h.flush()
    expect(h.archived).toEqual([])
    h.archiver.pr('/wt', { number: 7, state: 'merged' })
    await h.flush()
    expect(h.archived).toEqual(['/wt'])
    // The next poll says merged again: nothing more.
    h.archiver.pr('/wt', { number: 7, state: 'merged' })
    await h.flush()
    expect(h.archived).toEqual(['/wt'])
  })

  it('archives a closed PR too, but not one already merged or closed before this window saw it open', async () => {
    const h = harness()
    h.archiver.pr('/old', { number: 3, state: 'merged' })
    h.archiver.pr('/wt', { number: 7, state: 'draft' })
    h.archiver.pr('/wt', { number: 7, state: 'closed' })
    await h.flush()
    expect(h.archived).toEqual(['/wt'])
  })

  it('waits while a session runs, then archives once it stops', async () => {
    const h = harness()
    h.set({ sessions: [{ status: 'running' }] })
    h.archiver.pr('/wt', { number: 7, state: 'open' })
    h.archiver.pr('/wt', { number: 7, state: 'merged' })
    await h.flush()
    expect(h.archived).toEqual([])
    expect(h.reads()).toBe(0)
    h.set({ sessions: [{ status: 'done_unread' }] })
    h.archiver.evaluateAll()
    await h.flush()
    expect(h.archived).toEqual(['/wt'])
  })

  it('does nothing when the button is not at 归档 (a reused branch, uncommitted files), nor with the setting off', async () => {
    const h = harness({ chain: () => atExits })
    h.archiver.pr('/wt', { number: 7, state: 'open' })
    h.archiver.pr('/wt', { number: 7, state: 'closed' })
    await h.flush()
    expect(h.archived).toEqual([])
    const off = harness()
    off.set({ on: false })
    off.archiver.pr('/wt', { number: 7, state: 'open' })
    off.archiver.pr('/wt', { number: 7, state: 'merged' })
    await off.flush()
    expect(off.archived).toEqual([])
    expect(off.archiver.armed().size).toBe(0)
  })

  it('forgets a close once the PR is reopened', async () => {
    const h = harness()
    h.set({ sessions: [{ status: 'running' }] })
    h.archiver.pr('/wt', { number: 7, state: 'open' })
    h.archiver.pr('/wt', { number: 7, state: 'closed' })
    h.archiver.pr('/wt', { number: 7, state: 'open' })
    h.set({ sessions: [] })
    h.archiver.evaluateAll()
    await h.flush()
    expect(h.archived).toEqual([])
  })

  it('says why when the archive did not go through', async () => {
    const said: string[] = []
    const archiver = createAutoArchiver({
      view: () => view(),
      readState: async () => atArchive,
      archive: async () => ({ ok: false, message: '这个仓库的 archive 脚本要先在 Mac 上批准一次' }),
      say: (_w, text) => said.push(text),
      now: () => 0,
      later: () => () => {}
    })
    archiver.pr('/wt', { number: 7, state: 'open' })
    archiver.pr('/wt', { number: 7, state: 'merged' })
    await new Promise((r) => setTimeout(r, 0))
    expect(said).toEqual(['没有自动归档：这个仓库的 archive 脚本要先在 Mac 上批准一次'])
  })
})

describe('createAutoArchiver · path ②', () => {
  it('archives after 推送 of the base once the button stands at 归档', async () => {
    const h = harness()
    h.archiver.basePush('/wt', { sha: 'c'.repeat(40), at: 1_000 })
    await h.flush()
    expect(h.archived).toEqual(['/wt'])
  })

  it('reads again while the state is still being checked', async () => {
    let state = button('merge', null, true)
    const h = harness({ chain: () => state })
    h.archiver.basePush('/wt', { sha: 'd'.repeat(40), at: 1_000 })
    await h.flush()
    expect(h.archived).toEqual([])
    state = atArchive
    await h.advance(AUTO_ARCHIVE.recheckMs)
    expect(h.archived).toEqual(['/wt'])
  })
})
