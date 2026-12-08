import { describe, expect, it } from 'vitest'
import { AgentError, CdpSession, type DebuggerLike } from './cdp'
import { capText, formatConsole, formatNetwork, MAX_TEXT, PAGE_NOTE, parseKeyPress, renderAxTree, runBrowserOp, type AgentHost, type AgentPage, type AxNode } from './agent'

const ax = (nodeId: string, role: string, name: string, extra: Partial<AxNode> = {}): AxNode => ({ nodeId, role: { value: role }, name: { value: name }, ...extra })

describe('renderAxTree', () => {
  const nodes: AxNode[] = [
    ax('1', 'RootWebArea', 'Demo', { childIds: ['2', '3', '4', '5', '9'] }),
    ax('2', 'heading', 'Welcome', { childIds: ['21'], properties: [{ name: 'level', value: { value: 1 } }] }),
    ax('21', 'StaticText', 'Welcome'),
    ax('3', 'generic', '', { childIds: ['31', '32'] }),
    ax('31', 'button', 'Save', { backendDOMNodeId: 101, childIds: ['311'] }),
    ax('311', 'StaticText', 'Save'),
    ax('32', 'textbox', 'Email', { backendDOMNodeId: 102, value: { value: 'a@b.c' }, properties: [{ name: 'required', value: { value: true } }] }),
    ax('4', 'link', 'Docs', { backendDOMNodeId: 103, properties: [{ name: 'url', value: { value: 'http://localhost:1/docs' } }] }),
    ax('5', 'checkbox', 'Agree', { backendDOMNodeId: 104, properties: [{ name: 'checked', value: { value: 'true' } }] }),
    ax('9', 'paragraph', '', { ignored: false, childIds: ['91', '92'] }),
    ax('91', 'StaticText', 'Some text'),
    ax('92', 'button', 'Hidden', { ignored: true, backendDOMNodeId: 105 })
  ]

  it('prints an indented outline with a ref on every actionable node, in order', () => {
    const tree = renderAxTree(nodes)
    expect(tree.text).toBe(
      [
        '- heading "Welcome" level=1',
        '- button "Save" [e1]',
        '- textbox "Email" value="a@b.c" required [e2]',
        '- link "Docs" href=http://localhost:1/docs [e3]',
        '- checkbox "Agree" checked [e4]',
        '- paragraph',
        '  - text "Some text"'
      ].join('\n')
    )
    expect([...tree.refs]).toEqual([
      ['e1', 101],
      ['e2', 102],
      ['e3', 103],
      ['e4', 104]
    ])
  })

  it('skips ignored nodes and says nothing for an empty page', () => {
    expect(renderAxTree([]).count).toBe(0)
    expect(renderAxTree([ax('1', 'RootWebArea', 'x', { childIds: ['2'] }), ax('2', 'button', 'Gone', { ignored: true, backendDOMNodeId: 1 })]).refs.size).toBe(0)
  })

  it('does not follow a cycle or a very deep tree forever', () => {
    const deep: AxNode[] = Array.from({ length: 200 }, (_, i) => ax(String(i), 'group', `g${i}`, { childIds: [String(i + 1)] }))
    expect(renderAxTree(deep).count).toBeLessThan(80)
  })
})

describe('parseKeyPress', () => {
  it('reads named keys, characters and modifiers', () => {
    expect(parseKeyPress('Enter')).toMatchObject({ key: 'Enter', code: 'Enter', vk: 13, text: '\r', modifiers: 0 })
    expect(parseKeyPress('Tab')).toEqual({ key: 'Tab', code: 'Tab', vk: 9, modifiers: 0 })
    expect(parseKeyPress('ArrowDown')).toMatchObject({ key: 'ArrowDown', vk: 40 })
    expect(parseKeyPress('Backspace')).toMatchObject({ vk: 8 })
    expect(parseKeyPress('a')).toEqual({ key: 'a', code: 'KeyA', vk: 65, modifiers: 0, text: 'a' })
    expect(parseKeyPress('Shift+Tab')).toMatchObject({ key: 'Tab', modifiers: 8 })
    expect(parseKeyPress('Control+Alt+x')).toMatchObject({ modifiers: 3, commands: ['cut'] })
  })

  it('makes Meta+a a select-all command and types nothing for it', () => {
    const press = parseKeyPress('Meta+a')
    expect(press).toMatchObject({ key: 'a', code: 'KeyA', modifiers: 4, commands: ['selectAll'] })
    expect(press?.text).toBeUndefined()
  })

  it('reads + as a key and refuses unknown names', () => {
    expect(parseKeyPress('Control++')).toMatchObject({ key: '+', modifiers: 2 })
    expect(parseKeyPress('+')).toMatchObject({ key: '+', modifiers: 0 })
    expect(parseKeyPress('Hyper+a')).toBeNull()
    expect(parseKeyPress('Foo')).toBeNull()
  })
})

describe('output caps and lists', () => {
  it('cuts long text with a note saying how much is left', () => {
    expect(capText('abc', 10)).toBe('abc')
    const cut = capText('x'.repeat(MAX_TEXT + 7))
    expect(cut.startsWith('x'.repeat(MAX_TEXT))).toBe(true)
    expect(cut.endsWith('… (cut: 7 more characters)')).toBe(true)
  })

  it('lists console errors first, then warnings, then the rest', () => {
    const text = formatConsole([
      { level: 'info', text: 'hi', where: '' },
      { level: 'warning', text: 'careful', where: 'a.js:1' },
      { level: 'error', text: 'boom', where: 'a.js:2' },
      { level: 'error', text: 'again', where: '' }
    ])
    expect(text.split('\n').slice(1)).toEqual(['error boom  (a.js:2)', 'error again', 'warn careful  (a.js:1)', 'info hi'])
    expect(formatConsole([])).toMatch(/no entries/)
  })

  it('lists requests with their status, failures marked', () => {
    const text = formatNetwork([
      { id: '1', method: 'GET', url: 'http://localhost:1/', status: 200, failed: null, type: 'document' },
      { id: '2', method: 'POST', url: 'http://localhost:1/api', status: null, failed: 'net::ERR_CONNECTION_REFUSED', type: 'fetch' },
      { id: '3', method: 'GET', url: 'http://localhost:1/slow', status: null, failed: null, type: '' }
    ])
    expect(text).toContain('GET 200 http://localhost:1/ (document)')
    expect(text).toContain('POST FAILED net::ERR_CONNECTION_REFUSED http://localhost:1/api (fetch)')
    expect(text).toContain('GET pending http://localhost:1/slow')
    expect(text).toContain('1 failed')
  })
})

/** A host with one page whose CDP calls are recorded. */
function fakeHost(initialUrl: string, answers: Record<string, unknown> = {}) {
  const calls: { method: string; params?: object }[] = []
  const dbg: DebuggerLike = {
    attach: () => {},
    detach: () => {},
    isAttached: () => true,
    sendCommand: (method, params) => {
      calls.push({ method, params })
      const answer = answers[method]
      return answer instanceof Error ? Promise.reject(answer) : Promise.resolve(answer ?? {})
    },
    on: () => undefined
  }
  const cdp = new CdpSession(dbg, () => false)
  let url = initialUrl
  const started: string[] = []
  const page: AgentPage = { cdp, url: () => url, title: () => 'Title', isLoading: () => false, waitLoaded: () => Promise.resolve(null), park: () => Promise.resolve(() => {}), start: () => void 0 }
  const host: AgentHost = {
    currentUrl: () => url,
    page: () => (url ? page : null),
    prepare: (_w, next) => {
      started.push(next)
      url = next
      return page
    },
    reload: () => void 0
  }
  return { host, calls, cdp, started }
}

const ctx = { sessionId: 's-1', worktree: '/tmp/wt', deadline: Date.now() + 600_000 }

describe('runBrowserOp scope rules', () => {
  it('refuses open of a web site and of anything that is not an address', async () => {
    const t = fakeHost('')
    expect(await runBrowserOp(t.host, ctx, { do: 'open', address: 'https://example.com' })).toMatchObject({ ok: false, failure: 'not_allowed' })
    expect(await runBrowserOp(t.host, ctx, { do: 'open', address: 'example.com' })).toMatchObject({ ok: false, failure: 'not_allowed' })
    expect(await runBrowserOp(t.host, ctx, { do: 'open', address: 'javascript:alert(1)' })).toMatchObject({ ok: false, failure: 'invalid_request' })
    expect(t.started).toEqual([])
  })

  it('opens a port on this machine and a LAN address, and prints the final URL and title', async () => {
    const t = fakeHost('')
    const result = await runBrowserOp(t.host, ctx, { do: 'open', address: '5173' })
    expect(result).toMatchObject({ ok: true })
    expect(result.text).toContain(PAGE_NOTE)
    expect(result.text).toContain('URL: http://localhost:5173/')
    expect(result.text).toContain('Title: Title')
    expect(await runBrowserOp(t.host, ctx, { do: 'open', address: '192.168.1.20:3000' })).toMatchObject({ ok: true })
    expect(t.started).toEqual(['http://localhost:5173/', 'http://192.168.1.20:3000/'])
  })

  it('refuses every command while the page is on a web site, without touching it', async () => {
    const t = fakeHost('https://example.com/')
    for (const op of [{ do: 'snapshot' }, { do: 'screenshot' }, { do: 'console' }, { do: 'network' }, { do: 'eval', js: '1' }, { do: 'press', key: 'Enter' }, { do: 'click', ref: 'e1' }, { do: 'reload' }] as const) {
      expect(await runBrowserOp(t.host, ctx, op)).toMatchObject({ ok: false, failure: 'not_allowed' })
    }
    expect(t.calls).toEqual([])
  })

  it('says there is no page when the worktree never opened one', async () => {
    const t = fakeHost('')
    expect(await runBrowserOp(t.host, ctx, { do: 'snapshot' })).toMatchObject({ ok: false, failure: 'not_found' })
  })
})

describe('runBrowserOp commands', () => {
  const tree = { nodes: [ax('1', 'RootWebArea', 'Demo', { childIds: ['2'] }), ax('2', 'button', 'Go', { backendDOMNodeId: 42 })] }

  it('snapshot lists refs, and click needs one from it', async () => {
    const t = fakeHost('http://localhost:1/', { 'Accessibility.getFullAXTree': tree, 'DOM.getBoxModel': { model: { content: [10, 10, 30, 10, 30, 30, 10, 30] } } })
    expect(await runBrowserOp(t.host, ctx, { do: 'click', ref: 'e1' })).toMatchObject({ ok: false, failure: 'not_found' })
    const snap = await runBrowserOp(t.host, ctx, { do: 'snapshot' })
    expect(snap.text).toContain(PAGE_NOTE)
    expect(snap.text).toContain('- button "Go" [e1]')
    expect(await runBrowserOp(t.host, ctx, { do: 'click', ref: 'e1' })).toEqual({ ok: true, text: 'Clicked e1.' })
    const mouse = t.calls.filter((c) => c.method === 'Input.dispatchMouseEvent').map((c) => (c.params as { type: string; x: number; y: number }))
    expect(mouse.map((m) => m.type)).toEqual(['mouseMoved', 'mousePressed', 'mouseReleased'])
    expect(mouse.every((m) => m.x === 20 && m.y === 20)).toBe(true)
    expect(t.calls.find((c) => c.method === 'DOM.scrollIntoViewIfNeeded')?.params).toEqual({ backendNodeId: 42 })
  })

  it('a ref whose node is gone fails with the snapshot-again message', async () => {
    const t = fakeHost('http://localhost:1/', { 'Accessibility.getFullAXTree': tree, 'DOM.scrollIntoViewIfNeeded': new Error('Could not find node with given id') })
    await runBrowserOp(t.host, ctx, { do: 'snapshot' })
    const result = await runBrowserOp(t.host, ctx, { do: 'click', ref: 'e1' })
    expect(result).toMatchObject({ ok: false, failure: 'not_found' })
    expect(result.text).toContain('wavi browser snapshot')
  })

  it('type focuses the node and inserts the text', async () => {
    const t = fakeHost('http://localhost:1/', { 'Accessibility.getFullAXTree': tree })
    await runBrowserOp(t.host, ctx, { do: 'snapshot' })
    expect(await runBrowserOp(t.host, ctx, { do: 'type', ref: 'e1', text: 'hello' })).toEqual({ ok: true, text: 'Typed 5 characters into e1.' })
    expect(t.calls.map((c) => c.method).slice(-2)).toEqual(['DOM.focus', 'Input.insertText'])
  })

  it('press sends a down and an up event, with the editing command for a shortcut', async () => {
    const t = fakeHost('http://localhost:1/')
    expect(await runBrowserOp(t.host, ctx, { do: 'press', key: 'Meta+a' })).toEqual({ ok: true, text: 'Pressed Meta+a.' })
    const keys = t.calls.filter((c) => c.method === 'Input.dispatchKeyEvent').map((c) => c.params as { type: string; commands?: string[]; text?: string })
    expect(keys.map((k) => k.type)).toEqual(['rawKeyDown', 'keyUp'])
    expect(keys[0]?.commands).toEqual(['selectAll'])
    expect(await runBrowserOp(t.host, ctx, { do: 'press', key: 'Meta+Foo+x' })).toMatchObject({ ok: false, failure: 'invalid_request' })
  })

  it('eval returns the value, or the error the script threw, behind the page-content line', async () => {
    const ok = fakeHost('http://localhost:1/', { 'Runtime.evaluate': { result: { type: 'object', value: { a: 1 } } } })
    const result = await runBrowserOp(ok.host, ctx, { do: 'eval', js: '({a:1})' })
    expect(result.text).toBe(`${PAGE_NOTE}\n${JSON.stringify({ a: 1 }, null, 2)}`)
    expect(ok.calls.find((c) => c.method === 'Runtime.evaluate')?.params).toMatchObject({ returnByValue: true, awaitPromise: true, timeout: 10_000 })
    const bad = fakeHost('http://localhost:1/', { 'Runtime.evaluate': { exceptionDetails: { text: 'Uncaught', exception: { description: 'ReferenceError: nope' } } } })
    expect(await runBrowserOp(bad.host, ctx, { do: 'eval', js: 'nope' })).toMatchObject({ ok: false, failure: 'failed' })
  })

  it('caps long eval output', async () => {
    const t = fakeHost('http://localhost:1/', { 'Runtime.evaluate': { result: { type: 'string', value: 'y'.repeat(MAX_TEXT * 2) } } })
    const result = await runBrowserOp(t.host, ctx, { do: 'eval', js: 'big' })
    expect(result.text.length).toBeLessThan(MAX_TEXT + 300)
    expect(result.text).toContain('… (cut: ')
  })

  it('console and network answer from the session buffers', async () => {
    const t = fakeHost('http://localhost:1/')
    t.cdp.console.push({ level: 'error', text: 'boom', where: 'a.js:1' })
    t.cdp.requests.push({ id: '1', method: 'GET', url: 'http://localhost:1/', status: 404, failed: null, type: 'document' })
    expect((await runBrowserOp(t.host, ctx, { do: 'console' })).text).toContain('error boom  (a.js:1)')
    expect((await runBrowserOp(t.host, ctx, { do: 'network' })).text).toContain('GET 404 http://localhost:1/ (document)')
  })

  it('a DevTools failure comes back as the result', async () => {
    const t = fakeHost('http://localhost:1/')
    const page = t.host.page(ctx.worktree)!
    t.host.page = () => ({ ...page, cdp: { ready: () => Promise.reject(new AgentError('Close DevTools on this page and try again.')) } as unknown as CdpSession })
    const result = await runBrowserOp(t.host, ctx, { do: 'snapshot' })
    expect(result).toEqual({ ok: false, failure: 'failed', text: 'Close DevTools on this page and try again.' })
  })
})

describe('runBrowserOp deadline', () => {
  it('does nothing for a command whose deadline passed while it waited behind a slow one', async () => {
    const t = fakeHost('http://localhost:1/', { 'Runtime.evaluate': { result: { type: 'number', value: 1 } } })
    const page = t.host.page(ctx.worktree)!
    let open: () => void = () => {}
    const slow = new Promise<null>((resolve) => (open = () => resolve(null)))
    t.host.page = () => ({ ...page, isLoading: () => true, waitLoaded: () => slow })
    const first = runBrowserOp(t.host, { ...ctx, deadline: Date.now() + 60_000 }, { do: 'snapshot' })
    const second = runBrowserOp(t.host, { ...ctx, deadline: Date.now() + 50 }, { do: 'eval', js: 'side effect' })
    await new Promise((resolve) => setTimeout(resolve, 120))
    open()
    await first
    expect(await second).toMatchObject({ ok: false, failure: 'wavi_unavailable' })
    expect(t.calls.some((c) => c.method === 'Runtime.evaluate')).toBe(false)
  })

  it('does not even look at a page for a deadline already past', async () => {
    const t = fakeHost('http://localhost:1/')
    expect(await runBrowserOp(t.host, { ...ctx, deadline: Date.now() - 1 }, { do: 'snapshot' })).toMatchObject({ failure: 'wavi_unavailable' })
    expect(t.calls).toEqual([])
  })
})
