import { chmodSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DispatchBroker } from './broker'
import { InboxStore } from './inbox-store'

const one = { socket: '/tmp/cc-socks/1.sock', token: 'secret-one' }
const two = { socket: '/tmp/cc-socks/2.sock', token: 'secret-two' }

describe('Claude inboxes on disk', () => {
  let dir: string
  let file: string
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'wavi-inboxes-'))
    file = join(dir, 'dispatch', 'inboxes.json')
  })
  afterEach(() => {
    vi.restoreAllMocks()
    rmSync(dir, { recursive: true, force: true })
  })

  const store = () => new InboxStore(() => file)
  const broker = () => new DispatchBroker<string>({ ownerOf: () => null, send: () => {}, store: store() })

  it('loads what was saved, in a 0600 file with no temporary file left', () => {
    expect(store().load()?.size).toBe(0)
    store().save(new Map([['s1', one]]))
    expect(store().load()).toEqual(new Map([['s1', one]]))
    expect(statSync(file).mode & 0o777).toBe(0o600)
    expect(readdirSync(join(dir, 'dispatch'))).toEqual(['inboxes.json'])
    // A temporary file left by a crash with looser rights does not pass them on.
    writeFileSync(`${file}.tmp`, 'left over')
    chmodSync(`${file}.tmp`, 0o644)
    store().save(new Map([['s1', two]]))
    expect(statSync(file).mode & 0o777).toBe(0o600)
  })

  it('reads a corrupt file as empty without logging it, and leaves out entries that are not inboxes', () => {
    const errors = vi.spyOn(console, 'error')
    store().save(new Map())
    for (const content of ['{"s1":{"socket":"/tmp/a.sock","token":"secret-', 'null', '[1]', '"text"']) {
      writeFileSync(file, content)
      expect(store().load()?.size).toBe(0)
    }
    expect(errors).not.toHaveBeenCalled()
    writeFileSync(file, JSON.stringify({ s1: one, s2: { socket: 'relative', token: 't' }, s3: { socket: '/a.sock' }, '../x y': two, s4: null }))
    expect([...store().load()!.keys()]).toEqual(['s1'])
  })

  it('does not write over a file it could not read, and reads it once it can', () => {
    const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
    store().save(new Map([['s1', one]]))
    chmodSync(file, 0o000)
    expect(store().load()).toBeNull()
    expect(errors.mock.calls[0]).toEqual(['[dispatch] could not read the inboxes:', 'EACCES'])
    const b = broker()
    b.setInbox('s2', two)
    // Kept for this run's deliveries, not yet on disk.
    expect(b.inboxOf('s2')).toEqual(two)
    chmodSync(file, 0o600)
    expect(JSON.parse(readFileSync(file, 'utf8'))).toEqual({ s1: one })
    expect(b.inboxOf('s1')).toEqual(one)
    b.setInbox('s3', one)
    expect([...store().load()!.keys()].sort()).toEqual(['s1', 's2', 's3'])
  })

  it('gives a new broker over the same file what the old one was told, until it is forgotten or pruned', () => {
    const first = broker()
    first.setInbox('s1', one)
    // A `wavi` call brings the inbox too, whether or not a window answers it.
    void first.call({ sessionId: 's2', command: { name: 'ls' }, inbox: two })
    expect(broker().inboxOf('s1')).toEqual(one)
    expect(broker().inboxOf('s2')).toEqual(two)
    first.forgetInbox('s1')
    expect(broker().inboxOf('s1')).toBeUndefined()
    broker().keepInboxes([])
    expect(broker().inboxOf('s2')).toBeUndefined()
  })

  it('writes only when the socket or token changed', () => {
    const kept = store()
    const save = vi.spyOn(kept, 'save')
    const b = new DispatchBroker<string>({ ownerOf: () => null, send: () => {}, store: kept })
    b.setInbox('s1', one)
    b.setInbox('s1', { ...one })
    b.forgetInbox('unknown')
    b.keepInboxes([{ id: 's1' }])
    expect(save).toHaveBeenCalledTimes(1)
    b.setInbox('s1', { ...one, token: 'new' })
    expect(save).toHaveBeenCalledTimes(2)
    expect(readFileSync(file, 'utf8')).toContain('"new"')
  })
})
