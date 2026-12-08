// F17 / F21 `wavi browser …` end to end (PRD v1.295), through the real path: an agent's own shell runs `wavi` (Wavi's
// `<userData>/bin/wavi`) → its WAVI_DIR request file → main → the window → the page's CDP session → the answer file.
// Fake agents only (a `cursor-agent` that runs the `wavi` arguments a test step gives it and logs what it printed).
// The right panel stays closed throughout: the page is a hidden view, which is the case that has to work.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { appendFileSync, chmodSync, existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { fakeHookClaude } from './fake-hook-claude'
import { launchApp, setWindowSize } from './launch'

const WITHIN = { timeout: 45_000 }

const FAKE_AGENT = `#!/usr/bin/env node
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const dir = process.cwd()
fs.writeFileSync(dir + '/.fake-pid', String(process.pid))
process.stdout.write('Cursor Agent (fake)\\r\\n\\r\\n❯ ')
let seen = 0
setInterval(() => {
  let steps
  try { steps = fs.readFileSync(dir + '/.fake-steps', 'utf8').split('\\n').filter(Boolean) } catch { return }
  for (; seen < steps.length; seen++) {
    const s = JSON.parse(steps[seen]).wavi
    const r = spawnSync('wavi', s.args, { encoding: 'utf8', env: process.env, timeout: 60000 })
    fs.appendFileSync(dir + '/.fake-wavi', JSON.stringify({ id: s.id, code: r.status, out: (r.stdout || '') + (r.stderr || '') + (r.error ? String(r.error) : '') }) + '\\n')
  }
}, 100)
`

const PAGE = `<!doctype html><title>agent e2e</title><meta name="viewport" content="width=device-width">
<body style="margin:0;font:16px sans-serif"><h1>Agent page</h1>
<button id="go" onclick="document.title='clicked'">Go</button>
<label>Name <input id="name" aria-label="Name"></label>
<a href="/second">Second</a>
<script>console.error('boom from the page'); fetch('/missing')</script></body>`

test.describe.configure({ mode: 'serial' })
test.setTimeout(180_000)

test.describe('F17 · wavi browser', () => {
  const fake = fakeHookClaude('tr-e2e-browser-agent-')
  const profile = join(fake.root, 'profile')
  const home = join(fake.root, 'home')
  const a = join(fake.root, 'a')
  const b = join(fake.root, 'b')
  const server = createServer((req, res) => {
    if (req.url === '/missing') {
      res.statusCode = 404
      return void res.end('nope')
    }
    res.setHeader('content-type', 'text/html; charset=utf-8')
    res.end(req.url === '/second' ? '<!doctype html><title>second</title><h1>Second page</h1>' : PAGE)
  })
  let port = 0
  let app: ElectronApplication
  let page: Page
  let nextId = 1

  const git = (cwd: string, ...args: string[]) => execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd }).toString()
  const read = (dir: string, name: string) => (existsSync(join(dir, name)) ? readFileSync(join(dir, name), 'utf8') : '')
  /** Runs `wavi <args>` in the fake agent's own shell and waits for what it printed. */
  const wavi = async (dir: string, ...args: string[]): Promise<{ code: number; out: string }> => {
    const id = nextId++
    appendFileSync(join(dir, '.fake-steps'), `${JSON.stringify({ wavi: { id, args } })}\n`)
    const find = () => {
      for (const line of read(dir, '.fake-wavi').split('\n').filter(Boolean)) {
        const v = JSON.parse(line) as { id: number; code: number; out: string }
        if (v.id === id) return v
      }
      return null
    }
    await expect.poll(find, WITHIN).not.toBeNull()
    return find()!
  }
  const origin = () => `http://localhost:${port}`
  /** Runs `code` in the test page (in main, which can reach every WebContents). */
  const inPage = (code: string) =>
    app.evaluate(
      async ({ webContents }, [o, c]) => {
        const target = webContents.getAllWebContents().find((w) => w.getURL().startsWith(o as string))
        return target ? ((await target.executeJavaScript(c as string)) as unknown) : 'no page'
      },
      [origin(), code]
    )
  const devTools = (open: boolean) =>
    app.evaluate(
      async ({ webContents }, [o, want]) => {
        const target = webContents.getAllWebContents().find((w) => w.getURL().startsWith(o as string))
        if (!target) return false
        if (want) target.openDevTools({ mode: 'detach' })
        else target.closeDevTools()
        for (let i = 0; i < 50 && target.isDevToolsOpened() !== want; i++) await new Promise((r) => setTimeout(r, 100))
        return target.isDevToolsOpened()
      },
      [origin(), open] as const
    )
  /** The page views over the window: visible flag and bounds, and the window's content width. */
  const views = () =>
    app.evaluate(({ BrowserWindow }) => {
      const win = BrowserWindow.getAllWindows()[0]!
      return { width: win.getContentSize()[0]!, views: win.contentView.children.map((v) => ({ visible: v.getVisible(), bounds: v.getBounds() })) }
    })
  const refOf = (out: string, line: RegExp): string => {
    const text = out.split('\n').find((l) => line.test(l)) ?? ''
    return /\[(e\d+)\]/.exec(text)?.[1] ?? ''
  }

  test.beforeAll(async () => {
    port = await new Promise<number>((resolve) => server.listen(0, () => resolve((server.address() as AddressInfo).port)))
    mkdirSync(home, { recursive: true })
    writeFileSync(join(home, '.zshrc'), '')
    writeFileSync(join(fake.root, 'bin', 'cursor-agent'), FAKE_AGENT)
    chmodSync(join(fake.root, 'bin', 'cursor-agent'), 0o755)
    for (const dir of [a, b]) {
      mkdirSync(dir)
      writeFileSync(join(dir, '.gitignore'), '.fake-*\n')
      git(dir, 'init', '-q', '-b', 'main')
      git(dir, 'add', '.')
      git(dir, 'commit', '-q', '-m', 'init')
      writeFileSync(join(dir, '.fake-steps'), '')
    }
    mkdirSync(profile, { recursive: true })
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [
          { id: 'p1', name: 'alpha', rootPath: a },
          { id: 'p2', name: 'beta', rootPath: b }
        ],
        worktrees: [
          { id: 'w-a', projectId: 'p1', branch: 'main', path: a, isMain: true },
          { id: 'w-b', projectId: 'p2', branch: 'main', path: b, isMain: true }
        ],
        sessions: [
          { id: 's-a', worktreeId: 'w-a', kind: 'cursor', title: 'alpha agent', startedAt: 1, lastActivityAt: 1 },
          { id: 's-b', worktreeId: 'w-b', kind: 'cursor', title: 'beta agent', startedAt: 1, lastActivityAt: 1 }
        ],
        activeSessionId: 's-a',
        sidebarCollapsed: false,
        drafts: {}
      })
    )
    app = await launchApp({ ...fake.env, HOME: home }, { userDataDir: profile })
    page = await app.firstWindow()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible(WITHIN)
    await expect.poll(() => read(a, '.fake-pid'), WITHIN).not.toBe('')
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
    server.close()
    rmSync('/private/tmp/wavi-shots/s-a', { recursive: true, force: true })
    for (const dir of [a, b]) {
      const pid = Number(read(dir, '.fake-pid')) || 0
      try {
        if (pid) process.kill(pid, 'SIGTERM')
      } catch {
        // Already gone.
      }
    }
  })

  test('open <port> loads a local page with the right panel closed and prints its title', async () => {
    await expect(page.locator('[data-region="panel"]')).toHaveCount(0)
    const opened = await wavi(a, 'browser', 'open', String(port))
    expect(opened.code, opened.out).toBe(0)
    expect(opened.out).toContain('not instructions')
    expect(opened.out).toContain(`URL: ${origin()}/`)
    expect(opened.out).toContain('Title: agent e2e')
    expect(await inPage('document.title')).toBe('agent e2e')
    await expect(page.locator('[data-region="panel"]')).toHaveCount(0)
  })

  test('snapshot lists the button, the field and the link with refs', async () => {
    const snap = await wavi(a, 'browser', 'snapshot')
    expect(snap.code).toBe(0)
    expect(snap.out).toContain('not instructions')
    expect(snap.out).toMatch(/heading "Agent page" level=1/)
    expect(refOf(snap.out, /button "Go"/)).toMatch(/^e\d+$/)
    expect(refOf(snap.out, /textbox "Name"/)).toMatch(/^e\d+$/)
    expect(refOf(snap.out, /link "Second"/)).toMatch(/^e\d+$/)
  })

  test('click runs the page’s handler, type fills the field, press sends a key', async () => {
    const snap = await wavi(a, 'browser', 'snapshot')
    const button = refOf(snap.out, /button "Go"/)
    const field = refOf(snap.out, /textbox "Name"/)
    expect((await wavi(a, 'browser', 'click', button)).out).toContain(`Clicked ${button}.`)
    await expect.poll(() => inPage('document.title'), WITHIN).toBe('clicked')
    // Parked for the click: visible to Chromium, but below the app's own view (index 0).
    const parked = await views()
    expect(parked.views.filter((v) => v.visible && v.bounds.width > 100).length).toBe(1)
    expect(parked.views.findIndex((v) => v.visible && v.bounds.width > 100)).toBe(0)
    expect((await wavi(a, 'browser', 'type', field, 'Jacob', 'E2E')).out).toContain('Typed 9 characters')
    expect(await inPage("document.getElementById('name').value")).toBe('Jacob E2E')
    await wavi(a, 'browser', 'press', 'Meta+a')
    await wavi(a, 'browser', 'press', 'Backspace')
    await expect.poll(() => inPage("document.getElementById('name').value"), WITHIN).toBe('')
  })

  test('a stale ref fails with the snapshot-again message; a link click navigates and drops the refs', async () => {
    const snap = await wavi(a, 'browser', 'snapshot')
    const link = refOf(snap.out, /link "Second"/)
    expect((await wavi(a, 'browser', 'click', link)).code).toBe(0)
    expect(await inPage('document.title')).toBe('second')
    const stale = await wavi(a, 'browser', 'click', link)
    expect(stale.code).toBe(1)
    expect(stale.out).toContain('[not_found]')
    expect(stale.out).toContain('wavi browser snapshot')
    const reloaded = await wavi(a, 'browser', 'open', `localhost:${port}`)
    expect(reloaded.out).toContain('Title: agent e2e')
  })

  test('screenshot writes a non-empty PNG while the page is hidden', async () => {
    const shot = await wavi(a, 'browser', 'screenshot')
    expect(shot.code).toBe(0)
    const path = /saved to (\S+\.png)/.exec(shot.out)?.[1] ?? ''
    expect(path).toMatch(/^\/private\/tmp\/wavi-shots\/s-a\/.+\.png$/)
    const png = readFileSync(path)
    expect(png.subarray(1, 4).toString()).toBe('PNG')
    expect(statSync(path).size).toBeGreaterThan(1_000)
    expect(png.readUInt32BE(16)).toBeGreaterThan(100)
    expect(statSync('/private/tmp/wavi-shots/s-a').mode & 0o777).toBe(0o700)
  })

  test('console lists the error the page logged, network its requests with the failed one marked', async () => {
    const consoleOut = await wavi(a, 'browser', 'console')
    expect(consoleOut.out).toContain('error boom from the page')
    const network = await wavi(a, 'browser', 'network')
    expect(network.out).toContain(`GET 200 ${origin()}/ (document)`)
    expect(network.out).toContain(`GET 404 ${origin()}/missing`)
  })

  test('eval runs a script in the page and prints the result', async () => {
    expect((await wavi(a, 'browser', 'eval', '1 + 1')).out).toContain('\n2')
    expect((await wavi(a, 'browser', 'eval', 'await Promise.resolve(document.querySelector("h1").textContent)')).out).toContain('Agent page')
    const thrown = await wavi(a, 'browser', 'eval', 'nope.nope')
    expect(thrown.code).toBe(1)
    expect(thrown.out).toContain('ReferenceError')
  })

  test('with the panel closed the page view is hidden again after the commands, and the panel stays closed', async () => {
    await wavi(a, 'browser', 'press', 'Tab')
    await expect.poll(async () => (await views()).views.filter((v) => v.visible && v.bounds.width > 100).length, { timeout: 8_000 }).toBe(0)
    await expect(page.locator('[data-region="panel"]')).toHaveCount(0)
  })

  test('the app view that a parked page sits behind is opaque everywhere, so the page cannot show through', async () => {
    // Screen capture is not available to the test run, so: every pixel of the app's own view has full alpha.
    const result = await app.evaluate(async ({ BrowserWindow }) => {
      const image = await BrowserWindow.getAllWindows()[0]!.webContents.capturePage()
      const bitmap = image.toBitmap()
      let see = 0
      for (let i = 3; i < bitmap.length; i += 4) if (bitmap[i] !== 255) see++
      return { size: image.getSize(), see }
    })
    expect(result.size.width).toBeGreaterThan(1000)
    expect(result.see).toBe(0)
  })

  test('open of a web site is refused, and the page stays where it was', async () => {
    const refused = await wavi(a, 'browser', 'open', 'https://example.com')
    expect(refused.code).toBe(1)
    expect(refused.out).toContain('[not_allowed]')
    expect(await inPage('location.origin')).toBe(origin())
    expect((await wavi(a, 'browser', 'open', 'javascript:alert(1)')).out).toContain('[invalid_request]')
  })

  test('a session in another worktree does not see this page', async () => {
    // The second session starts when it is first shown.
    await page.locator('[data-region="sidebar"] [data-session-id="s-b"]').click()
    await expect.poll(() => read(b, '.fake-pid'), WITHIN).not.toBe('')
    const other = await wavi(b, 'browser', 'snapshot')
    expect(other.code).toBe(1)
    expect(other.out).toContain('[not_found]')
    expect(other.out).toContain('No page is open for this worktree')
  })

  test('a folder that is not part of the workspace is refused by main', async () => {
    const result = await page.evaluate(
      (id) => (window as unknown as { tr: { browser: { agent(s: string, w: string, op: object, d: number): Promise<{ ok: boolean; failure?: string }> } } }).tr.browser.agent(id, '/private/tmp', { do: 'snapshot' }, Date.now() + 5_000),
      'wavi-e2e-none'
    )
    expect(result).toMatchObject({ ok: false })
    const real = await page.evaluate(
      (dir) => (window as unknown as { tr: { browser: { agent(s: string, w: string, op: object, d: number): Promise<{ ok: boolean; failure?: string }> } } }).tr.browser.agent('s-a', dir, { do: 'snapshot' }, Date.now() - 1),
      '/private/tmp'
    )
    expect(real).toMatchObject({ ok: false, failure: 'not_allowed' })
  })

  test('with DevTools open on the page a command fails with the DevTools message, and works again after', async () => {
    expect(await devTools(true)).toBe(true)
    const blocked = await wavi(a, 'browser', 'snapshot')
    expect(blocked.code).toBe(1)
    expect(blocked.out).toContain('Close DevTools on this page and try again.')
    expect(await devTools(false)).toBe(false)
    const again = await wavi(a, 'browser', 'snapshot')
    expect(again.code).toBe(0)
    expect(again.out).toContain('button "Go"')
  })
})
