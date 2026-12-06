import { mkdtempSync, rmSync } from 'node:fs'
import { request } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { DaemonHooks, HookJournal, JOURNAL_LIMIT, JOURNAL_PAYLOAD_MAX_CHARS } from './hooks'

const entry = (event: string, payload: unknown = { n: 1 }) => ({ event, agent: 'claude' as const, payload, at: 1 })

describe('HookJournal', () => {
  it('hands the missed events over oldest first, once', () => {
    const journal = new HookJournal()
    journal.record('s1', entry('UserPromptSubmit'))
    journal.record('s1', entry('Stop'))
    journal.record('s2', entry('SessionStart'))
    expect(journal.take('s1').map((e) => e.event)).toEqual(['UserPromptSubmit', 'Stop'])
    expect(journal.take('s1')).toEqual([])
    expect(journal.take('s2')).toHaveLength(1)
  })

  it('keeps only the latest events of a long absence', () => {
    const journal = new HookJournal()
    for (let i = 0; i < JOURNAL_LIMIT + 10; i++) journal.record('s1', entry(`E${i}`))
    const taken = journal.take('s1')
    expect(taken).toHaveLength(JOURNAL_LIMIT)
    expect(taken[0]?.event).toBe('E10')
  })

  it('keeps only the newest statusLine reading', () => {
    const journal = new HookJournal()
    journal.record('s1', entry('StatusLine', { n: 1 }))
    journal.record('s1', entry('PostToolUse'))
    journal.record('s1', entry('StatusLine', { n: 2 }))
    expect(journal.take('s1').map((e) => [e.event, e.payload])).toEqual([
      ['PostToolUse', { n: 1 }],
      ['StatusLine', { n: 2 }]
    ])
  })

  it('keeps only the newest inbox, and a long absence does not push it out', () => {
    const journal = new HookJournal()
    journal.record('s1', entry('WaviInbox', { n: 1 }))
    journal.record('s1', entry('Stop'))
    journal.record('s1', entry('WaviInbox', { n: 2 }))
    expect(journal.take('s1').map((e) => [e.event, e.payload])).toEqual([
      ['Stop', { n: 1 }],
      ['WaviInbox', { n: 2 }]
    ])
    journal.record('s1', entry('WaviInbox'))
    for (let i = 0; i < JOURNAL_LIMIT + 10; i++) journal.record('s1', entry(`E${i}`))
    const taken = journal.take('s1')
    expect(taken).toHaveLength(JOURNAL_LIMIT)
    expect(taken.slice(0, 2).map((e) => e.event)).toEqual(['WaviInbox', 'E11'])
  })

  it('discards an id’s journal when it is spawned again, not on an attach', () => {
    const journal = new HookJournal()
    for (const id of ['s1', 'g1', 's2']) journal.record(id, entry('WaviInbox'))
    journal.onRequest({ type: 'spawn', id: 's1', cwd: '/tmp', cols: 80, rows: 24 })
    journal.onRequest({ type: 'pipe-spawn', id: 'g1' } as Parameters<HookJournal['onRequest']>[0])
    journal.onRequest({ type: 'attach', id: 's2' })
    expect(journal.take('s1')).toEqual([])
    expect(journal.take('g1')).toEqual([])
    expect(journal.take('s2')).toHaveLength(1)
  })

  it('drops large payloads but keeps the event', () => {
    const journal = new HookJournal()
    journal.record('s1', entry('PostToolUse', { output: 'x'.repeat(JOURNAL_PAYLOAD_MAX_CHARS) }))
    expect(journal.take('s1')).toEqual([{ event: 'PostToolUse', agent: 'claude', payload: null, at: 1 }])
  })

  it('forgets sessions that are gone', () => {
    const journal = new HookJournal()
    journal.record('s1', entry('Stop'))
    journal.record('s2', entry('Stop'))
    journal.retain(new Set(['s2']))
    expect(journal.take('s1')).toEqual([])
    expect(journal.take('s2')).toHaveLength(1)
  })
})

describe('DaemonHooks with no app attached', () => {
  const post = (socketPath: string, token: string, event: string): Promise<number> =>
    new Promise((resolve, reject) => {
      const req = request({ socketPath, method: 'POST', path: `/hook/${event}?session=s1&agent=claude`, headers: { 'X-TR-Token': token, 'Content-Type': 'application/json' } }, (res) => {
        res.resume()
        res.on('end', () => resolve(res.statusCode ?? 0))
      })
      req.on('error', reject)
      req.end('{"socket":"/tmp/inbox.sock","token":"t"}')
    })

  it('journals the inbox and drops the other dispatch events', async () => {
    const dir = mkdtempSync(join(tmpdir(), 'tr-dh-'))
    const hooks = new DaemonHooks({ socketDir: join(dir, 'hooks'), tokenPath: join(dir, 'token'), known: () => true, relay: () => null, log: () => {} })
    await hooks.start()
    try {
      for (const event of ['WaviMessages', 'WaviInbox']) expect(await post(hooks.socketPath, hooks.token, event)).toBe(200)
      expect(hooks.journal.take('s1').map((e) => e.event)).toEqual(['WaviInbox'])
    } finally {
      await hooks.stop()
      rmSync(dir, { recursive: true, force: true })
    }
  })
})
