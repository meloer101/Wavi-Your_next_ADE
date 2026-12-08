// F17 浏览器 · `.html` files of the worktree (PRD v1.296): a path printed in the terminal and a double-click in the 文件
// view open the file as a `wavi-file:` page with its relative CSS / JS / image; the address cannot climb out of the
// worktree, follow a symlink out of it, name another worktree, or be reached from a web page; 「预览」 still shows the source.
import { expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdirSync, mkdtempSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launchApp, setWindowSize } from './launch'

const SESSION = 's-file'
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64')

interface Hook {
  readScreen(sessionId: string, scrollbackLines?: number): string
  size(sessionId: string): { cols: number; rows: number } | null
}

const idOf = (path: string) => createHash('sha256').update(path).digest('hex').slice(0, 16)

test.describe.configure({ mode: 'serial' })
test.setTimeout(60_000)

test.describe('F17 浏览器 · .html files', () => {
  const profile = mkdtempSync(join(tmpdir(), 'tr-e2e-bfile-'))
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-e2e-bfile-project-')))
  const project = join(base, 'main')
  const other = join(base, 'other')
  const id = idOf(project)
  const otherId = idOf(other)
  const web = createServer((req, res) => {
    res.setHeader('content-type', 'text/html; charset=utf-8')
    // A local page of the same worktree that tries to pull the worktree's files in.
    if (req.url === '/loader')
      return void res.end(
        `<title>loader</title><script src="wavi-file://${id}/site/app.js"></script><iframe src="wavi-file://${id}/site/index.html"></iframe><img src="wavi-file://${id}/site/logo.png">`
      )
    res.end('<title>web page</title><p>web</p>')
  })
  let webPort = 0
  let app: ElectronApplication
  let page: Page

  const panel = () => page.locator('[data-region="panel"]')
  const address = () => panel().getByRole('textbox', { name: '地址' })
  const switcher = () => page.locator('header').getByRole('group', { name: '右侧栏' })
  const tree = () => panel().getByRole('tree', { name: '文件' })
  const row = (path: string) => tree().locator(`[role="treeitem"][data-path="${path}"]`)
  const screen = () =>
    page.evaluate((s) => (globalThis as unknown as { __trTerminals?: Hook }).__trTerminals?.readScreen(s, 50) ?? '', SESSION)
  /** Runs `code` in the page whose URL starts with `prefix` (in main, which can reach every WebContents). */
  const inPage = (prefix: string, code: string) =>
    app.evaluate(
      async ({ webContents }, [p, c]) => {
        const target = webContents.getAllWebContents().find((w) => w.getURL().startsWith(p as string))
        return target ? ((await target.executeJavaScript(c as string)) as unknown) : 'no page'
      },
      [prefix, code]
    )
  const body = (prefix: string) => inPage(prefix, 'document.body.innerText')
  const go = async (url: string) => {
    await address().click()
    await address().fill(url)
    await address().press('Enter')
  }

  test.beforeAll(async () => {
    webPort = await new Promise<number>((resolve) => web.listen(0, () => resolve((web.address() as AddressInfo).port)))
    for (const dir of [project, other]) mkdirSync(join(dir, 'site'), { recursive: true })
    writeFileSync(
      join(project, 'site', 'index.html'),
      '<!doctype html><title>initial</title><link rel="stylesheet" href="style.css"><h1>file page</h1><img src="logo.png"><script src="app.js"></script>'
    )
    writeFileSync(join(project, 'site', 'style.css'), 'h1 { color: rgb(1, 2, 3) }')
    writeFileSync(join(project, 'site', 'app.js'), "document.title = 'set by app.js'")
    writeFileSync(join(project, 'site', 'logo.png'), PNG)
    writeFileSync(join(other, 'site', 'index.html'), '<title>other worktree</title>')
    writeFileSync(join(base, 'secret.txt'), 'top secret')
    writeFileSync(join(project, '.env'), 'KEY=1')
    mkdirSync(join(project, '.hidden'))
    writeFileSync(join(project, '.hidden', 'x.html'), 'x')
    symlinkSync(join(base, 'secret.txt'), join(project, 'site', 'leak.txt'))
    const git = (cwd: string, ...args: string[]) =>
      execFileSync('git', ['-c', 'user.email=e2e@example.com', '-c', 'user.name=e2e', '-c', 'commit.gpgsign=false', ...args], { cwd })
    git(project, 'init', '-q', '-b', 'main')
    git(project, 'add', 'site/index.html', 'site/style.css', 'site/app.js', 'site/logo.png')
    git(project, 'commit', '-q', '-m', 'init')
    writeFileSync(
      join(profile, 'workspace.json'),
      JSON.stringify({
        version: 2,
        projects: [{ id: 'p1', name: 'demo', rootPath: project }],
        worktrees: [
          { id: 'w1', projectId: 'p1', branch: 'main', path: project, isMain: true },
          { id: 'w2', projectId: 'p1', branch: 'other', path: other, isMain: false }
        ],
        sessions: [{ id: SESSION, worktreeId: 'w1', kind: 'shell', title: 'html preview', startedAt: 1, lastActivityAt: 1 }],
        activeSessionId: SESSION,
        sidebarCollapsed: false,
        rightPanel: null,
        drafts: {}
      })
    )
    app = await launchApp({}, { userDataDir: profile, args: ['--host-resolver-rules=MAP site.example 127.0.0.1'] })
    page = await app.firstWindow()
    await page.addInitScript(() => {
      ;(globalThis as unknown as { __TR_TERMINAL_PROBE__: boolean }).__TR_TERMINAL_PROBE__ = true
    })
    await page.reload()
    await setWindowSize(app, page, 1440, 900)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toBeVisible({ timeout: 20_000 })
  })

  test.afterAll(async () => {
    await app?.close().catch(() => {})
    web.close()
  })

  test('a path printed in the terminal opens the file in the browser with its CSS, script and image', async () => {
    await expect(panel()).toHaveCount(0)
    await page.locator('[data-region="terminal"] .xterm').first().click()
    await page.keyboard.type("clear; printf '%s\\n' site/index.html")
    await page.keyboard.press('Enter')
    await expect.poll(async () => (await screen()).split('\n')[0]?.trim()).toBe('site/index.html')
    const box = await page.locator('[data-region="terminal"] .xterm-screen').first().boundingBox()
    const size = await page.evaluate((s) => (globalThis as unknown as { __trTerminals: Hook }).__trTerminals.size(s), SESSION)
    if (!box || !size) throw new Error('no terminal')
    const at = { x: box.x + (box.width / size.cols) * 4.5, y: box.y + (box.height / size.rows) * 0.5 }
    await page.mouse.move(at.x, at.y)
    await expect(page.locator('[data-region="terminal"] .xterm').first()).toHaveAttribute('title', /^site\/index\.html/)
    await page.mouse.click(at.x, at.y)
    const url = `wavi-file://${id}/site/index.html`
    await expect(address()).toHaveValue(url)
    const prefix = `wavi-file://${id}/`
    await page.waitForTimeout(500)
    await expect.poll(() => inPage(prefix, 'document.title'), { timeout: 15_000 }).toBe('set by app.js')
    expect(await inPage(prefix, "getComputedStyle(document.querySelector('h1')).color")).toBe('rgb(1, 2, 3)')
    expect(await inPage(prefix, "document.querySelector('img').naturalWidth")).toBe(1)
    expect(await inPage(prefix, 'typeof window.tr + "|" + typeof require')).toBe('undefined|undefined')
    // The page's partition is the worktree's, and only it serves the scheme.
    expect(
      await app.evaluate(({ session }, [local, webPartition]) => [local, webPartition].map((p) => session.fromPartition(p as string).protocol.isProtocolHandled('wavi-file')), [
        `persist:tr-browser:${id}`,
        'persist:tr-browser:web'
      ])
    ).toEqual([true, false])
  })

  test('refuses a path above the worktree, a symlink out of it and another worktree\'s id', async () => {
    const prefix = `wavi-file://${id}/`
    // The URL parser resolves `..` and `%2e%2e` away: they land inside the worktree, where nothing is.
    await go(`wavi-file://${id}/../secret.txt`)
    await expect.poll(() => body(prefix), { timeout: 15_000 }).toBe('Not found')
    await go(`wavi-file://${id}/site/%2e%2e/%2e%2e/secret.txt`)
    await expect.poll(() => body(prefix)).toBe('Not found')
    await go(`wavi-file://${id}/site/leak.txt`)
    await expect.poll(() => body(prefix)).toBe('Forbidden')
    expect(await body(prefix)).not.toContain('top secret')
    await go(`wavi-file://${otherId}/site/index.html`)
    await expect.poll(() => body(`wavi-file://${otherId}/`)).toBe('Not found')
    // Dotfiles and dot directories are not served.
    await go(`wavi-file://${id}/.env`)
    await expect.poll(() => body(prefix)).toBe('Not found')
    await go(`wavi-file://${id}/.hidden/x.html`)
    await expect.poll(() => body(prefix)).toBe('Not found')
    // A directory is not listed.
    await go(`wavi-file://${id}/site/`)
    await expect.poll(() => body(prefix)).toBe('Not found')
  })

  test('serves byte ranges, streams, and marks its responses', async () => {
    await go(`wavi-file://${id}/site/index.html`)
    const prefix = `wavi-file://${id}/`
    await expect.poll(() => inPage(prefix, 'document.title'), { timeout: 15_000 }).toBe('set by app.js')
    const probe = (init: string) =>
      inPage(prefix, `fetch('app.js', ${init}).then(async (r) => [r.status, r.headers.get('content-range'), r.headers.get('accept-ranges'), r.headers.get('x-content-type-options'), r.headers.get('content-security-policy'), await r.text()])`)
    expect(await probe("{ headers: { Range: 'bytes=0-7' } }")).toEqual([206, 'bytes 0-7/32', 'bytes', 'nosniff', "frame-ancestors 'self'", 'document'])
    expect(await probe("{ headers: { Range: 'bytes=-5' } }")).toEqual([206, 'bytes 27-31/32', 'bytes', 'nosniff', "frame-ancestors 'self'", "p.js'"])
    expect((await probe("{ headers: { Range: 'bytes=500-' } }")) as unknown[]).toHaveLength(6)
    expect(((await probe("{ headers: { Range: 'bytes=500-' } }")) as unknown[])[0]).toBe(416)
    expect(((await probe('{}')) as unknown[]).slice(0, 5)).toEqual([200, null, 'bytes', 'nosniff', "frame-ancestors 'self'"])
  })

  test('a local http page of the same worktree cannot load its files as script, frame or image', async () => {
    const loader = `http://localhost:${webPort}/loader`
    await go(loader)
    await expect.poll(() => inPage(loader, 'document.title'), { timeout: 15_000 }).toBe('loader')
    await page.waitForTimeout(1000)
    // app.js would have set the title.
    expect(await inPage(loader, 'document.title')).toBe('loader')
    expect(await inPage(loader, "document.querySelector('img').naturalWidth")).toBe(0)
    // The frame request is cancelled: the frame never shows the page.
    const frameText = await app.evaluate(async ({ webContents }, l) => {
      const frame = webContents.getAllWebContents().find((w) => w.getURL() === l)?.mainFrame.frames[0]
      if (!frame) return 'no frame'
      try {
        return (await frame.executeJavaScript('document.body ? document.body.innerText : ""')) as string
      } catch {
        return 'unreadable'
      }
    }, loader)
    expect(frameText).not.toContain('file page')
    expect(frameText).not.toBe('no frame')
  })

  test('a web page cannot open a file address', async () => {
    // Any page of the web partition will do (a system proxy may answer for the host instead of the test server).
    const site = `http://site.example:${webPort}`
    await go(`${site}/`)
    await expect.poll(() => inPage(site, 'location.href'), { timeout: 15_000 }).toBe(`${site}/`)
    await inPage(site, `location.href = 'wavi-file://${id}/site/index.html'; 1`)
    await page.waitForTimeout(1500)
    expect(await inPage(site, 'location.href')).toBe(`${site}/`)
    expect(await inPage(`wavi-file://${id}/`, 'location.href')).toBe('no page')
  })

  test('double-click on an html file in the 文件 view opens it in the browser; 预览 still shows the source', async () => {
    await switcher().getByRole('button', { name: '文件' }).click()
    await expect(tree()).toBeVisible()
    await row('site').click()
    await expect(row('site/index.html')).toBeVisible()
    await row('site/index.html').dblclick()
    await expect(address()).toHaveValue(`wavi-file://${id}/site/index.html`)
    await expect.poll(() => inPage(`wavi-file://${id}/`, 'document.title'), { timeout: 15_000 }).toBe('set by app.js')

    await switcher().getByRole('button', { name: '文件' }).click()
    await expect(tree()).toBeVisible()
    await row('site/index.html').click({ button: 'right' })
    await page.getByRole('menu').getByRole('menuitem', { name: /^预览/ }).click()
    const preview = panel().getByTestId('file-preview')
    await expect(preview).toBeVisible()
    await expect(preview).toContainText('<h1>file page</h1>')
  })
})
