import { describe, expect, it, vi } from 'vitest'
import { AgentError, CdpSession, DEVTOOLS_OPEN, IDLE_DETACH_MS, MAX_CONSOLE, MAX_REQUESTS, type DebuggerLike } from './cdp'

function fake() {
  const listeners: { message?: (e: unknown, m: string, p: Record<string, unknown>) => void; detach?: (e: unknown, r: string) => void } = {}
  const calls: string[] = []
  const state = { attached: false, attachFails: false }
  const dbg: DebuggerLike = {
    attach: () => {
      if (state.attachFails) throw new Error('Another debugger is already attached')
      state.attached = true
    },
    detach: () => {
      state.attached = false
    },
    isAttached: () => state.attached,
    sendCommand: (method) => {
      calls.push(method)
      if (method === 'Hang.call') return new Promise(() => {})
      return Promise.resolve({})
    },
    on: ((event: 'message' | 'detach', listener: never) => {
      listeners[event] = listener
    }) as DebuggerLike['on']
  }
  let devTools = false
  const session = new CdpSession(dbg, () => devTools)
  const emit = (method: string, params: Record<string, unknown>) => listeners.message?.({}, method, params)
  return { session, emit, calls, state, listeners, setDevTools: (open: boolean) => (devTools = open) }
}

describe('CdpSession', () => {
  it('gives up on a call after the timeout it was given', async () => {
    const t = fake()
    await expect(t.session.send('Hang.call', {}, 20)).rejects.toThrow('did not answer Hang.call in 0.02 s')
  })

  it('attaches once, turns the domains on, and attaches again after a detach', async () => {
    const t = fake()
    await t.session.send('Page.reload')
    await t.session.send('Page.reload')
    expect(t.calls.filter((c) => c.endsWith('.enable'))).toEqual(['Page.enable', 'DOM.enable', 'Runtime.enable', 'Log.enable', 'Network.enable'])
    t.state.attached = false
    t.listeners.detach?.({}, 'target closed')
    await t.session.send('Page.reload')
    expect(t.calls.filter((c) => c === 'Page.enable')).toHaveLength(2)
  })

  it('fails with the DevTools message while DevTools is open on the page', async () => {
    const t = fake()
    t.setDevTools(true)
    await expect(t.session.ready()).rejects.toThrow(DEVTOOLS_OPEN)
    t.setDevTools(false)
    t.state.attachFails = true
    await expect(t.session.ready()).rejects.toBeInstanceOf(AgentError)
    t.setDevTools(true)
    await expect(t.session.ready()).rejects.toThrow(DEVTOOLS_OPEN)
  })

  it('keeps console entries, drops them with a new document and keeps the newest MAX_CONSOLE', () => {
    const t = fake()
    t.emit('Runtime.consoleAPICalled', { type: 'error', args: [{ type: 'string', value: 'boom' }, { type: 'number', value: 3 }], stackTrace: { callFrames: [{ url: 'http://localhost:1/app.js', lineNumber: 11 }] } })
    t.emit('Runtime.exceptionThrown', { exceptionDetails: { text: 'Uncaught', exception: { description: 'ReferenceError: x is not defined' }, url: 'http://localhost:1/', lineNumber: 0 } })
    t.emit('Log.entryAdded', { entry: { level: 'warning', text: 'cookie', url: '' } })
    expect(t.session.console).toEqual([
      { level: 'error', text: 'boom 3', where: 'app.js:12' },
      { level: 'error', text: 'Uncaught ReferenceError: x is not defined', where: 'localhost:1:1' },
      { level: 'warning', text: 'cookie', where: '' }
    ])
    t.emit('Page.frameNavigated', { frame: { parentId: 'main' } })
    expect(t.session.console).toHaveLength(3)
    t.emit('Page.frameNavigated', { frame: {} })
    expect(t.session.console).toHaveLength(0)
    for (let i = 0; i < MAX_CONSOLE + 5; i++) t.emit('Runtime.consoleAPICalled', { type: 'log', args: [{ type: 'number', value: i }] })
    expect(t.session.console).toHaveLength(MAX_CONSOLE)
    expect(t.session.console.at(-1)?.text).toBe(String(MAX_CONSOLE + 4))
  })

  it('drops the refs with a new document', () => {
    const t = fake()
    t.session.refs = new Map([['e1', 7]])
    t.emit('Page.frameNavigated', { frame: {} })
    expect(t.session.refs.size).toBe(0)
  })

  it('records requests with their status, failures and redirects, in a bounded ring', () => {
    const t = fake()
    t.emit('Network.requestWillBeSent', { requestId: '1', type: 'Document', request: { method: 'GET', url: 'http://localhost:1/' } })
    t.emit('Network.responseReceived', { requestId: '1', response: { status: 200 } })
    t.emit('Network.requestWillBeSent', { requestId: '2', type: 'Fetch', request: { method: 'POST', url: 'http://localhost:1/api' } })
    t.emit('Network.loadingFailed', { requestId: '2', errorText: 'net::ERR_CONNECTION_REFUSED' })
    t.emit('Network.requestWillBeSent', { requestId: '3', request: { method: 'GET', url: 'http://localhost:1/a' } })
    t.emit('Network.requestWillBeSent', { requestId: '3', request: { method: 'GET', url: 'http://localhost:1/b' }, redirectResponse: { status: 302 } })
    expect(t.session.requests.map((r) => [r.method, r.url, r.status, r.failed])).toEqual([
      ['GET', 'http://localhost:1/', 200, null],
      ['POST', 'http://localhost:1/api', null, 'net::ERR_CONNECTION_REFUSED'],
      ['GET', 'http://localhost:1/a', 302, null],
      ['GET', 'http://localhost:1/b', null, null]
    ])
    for (let i = 0; i < MAX_REQUESTS + 10; i++) t.emit('Network.requestWillBeSent', { requestId: `r${i}`, request: { method: 'GET', url: `http://localhost:1/${i}` } })
    expect(t.session.requests).toHaveLength(MAX_REQUESTS)
  })

  it('lets go of the debugger after 5 minutes without a command, drops what it recorded, and attaches again', async () => {
    vi.useFakeTimers()
    try {
      const t = fake()
      await t.session.send('Page.reload')
      t.emit('Runtime.consoleAPICalled', { type: 'error', args: [{ type: 'string', value: 'old' }] })
      t.session.refs = new Map([['e1', 1]])
      await vi.advanceTimersByTimeAsync(IDLE_DETACH_MS - 1000)
      expect(t.state.attached).toBe(true)
      await vi.advanceTimersByTimeAsync(2000)
      expect(t.state.attached).toBe(false)
      expect(t.session.console).toHaveLength(0)
      expect(t.session.refs.size).toBe(0)
      expect(t.session.takeReset()).toBe(true)
      expect(t.session.takeReset()).toBe(false)
      await t.session.send('Page.reload')
      expect(t.state.attached).toBe(true)
      expect(t.calls.filter((c) => c === 'Page.enable')).toHaveLength(2)
    } finally {
      vi.useRealTimers()
    }
  })
})
