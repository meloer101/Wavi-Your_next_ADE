// What src/main/repo-scripts.ts adds on top of the shared rules, for the native app's Swift port to replay (PRD §6.21:
// the TS implementation is the behaviour reference until N5): the approval hash, readRepoSettings' problems for a
// settings path that is not a readable small file, and the confirmation sheet `approve` shows, in both languages.
// Real files and git repos in a temporary folder; only paths below it are used, and none is written to the vectors.
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/repo-scripts.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/RepoScriptsTests.swift (texts) and
// mac/WaviPackage/Tests/WaviCoreTests/RepoScriptsServiceTests.swift (hashes and the same folders).
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from '@shared/i18n'
import type { ConfirmOptions } from '@shared/lifecycle'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/repo-scripts-main.json')

const base = await vi.hoisted(async () => {
  const fs = await import('node:fs')
  const os = await import('node:os')
  const path = await import('node:path')
  return fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'tr-repo-scripts-vectors-')))
})
vi.mock('./settings', () => ({ getSettings: () => ({ ports: { base: 41000 } }) }))
vi.mock('./workspace-store', () => ({ isWorkspaceDir: () => true }))
const asked = vi.hoisted(() => [] as ConfirmOptions[])
vi.mock('./confirm', () => ({
  confirm: async (options: ConfirmOptions) => {
    asked.push(options)
    return false
  }
}))
const handlers = vi.hoisted(() => new Map<string, (event: unknown, ...args: unknown[]) => unknown>())
vi.mock('electron', () => ({
  app: { getPath: () => base, on: () => {} },
  ipcMain: { handle: (channel: string, handler: (event: unknown, ...args: unknown[]) => unknown) => handlers.set(channel, handler) },
  BrowserWindow: { fromWebContents: () => null }
}))

afterAll(() => rmSync(base, { recursive: true, force: true }))

type Main = typeof import('./repo-scripts')
let R: Main
let setLang: (lang: Lang) => void
let IPC: typeof import('@shared/ipc').IPC

beforeAll(async () => {
  vi.resetModules()
  R = await import('./repo-scripts')
  ;({ setLang } = await import('@shared/i18n'))
  ;({ IPC } = await import('@shared/ipc'))
  R.registerRepoScriptHandlers()
})

const env = { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' }
const git = (cwd: string, ...args: string[]) => execFileSync('git', ['-c', 'commit.gpgsign=false', ...args], { cwd, env }).toString()

const HASHED: Array<Record<string, string>> = [
  {},
  { setup: 'npm ci' },
  { setup: 'npm ci', run: 'npm run dev' },
  { setup: 'npm ci', run: 'npm run dev', archive: 'make clean', test: 'pnpm test' },
  { test: 'pnpm test' },
  { run: 'echo 中文 😀 "q" \\ \n\t' }
]

// [folder below the temp folder, what is at <folder>/.tr/settings.toml]
const FOLDERS: Array<[string, 'missing' | 'dir' | 'large' | 'limit' | string]> = [
  ['no-file', 'missing'],
  ['a-directory', 'dir'],
  ['too-large', 'large'],
  ['at-the-limit', 'limit'],
  ['plain-folder', '[scripts]\nsetup = "npm ci"\nrun = "npm run dev"\n'],
  ['broken', '[scripts\n']
]

function makeFolders(): void {
  for (const [name, kind] of FOLDERS) {
    const dir = join(base, name)
    mkdirSync(join(dir, '.tr'), { recursive: true })
    const file = join(dir, '.tr', 'settings.toml')
    if (kind === 'dir') mkdirSync(file)
    else if (kind === 'large') writeFileSync(file, `# ${'x'.repeat(64 * 1024)}\n`)
    else if (kind === 'limit') writeFileSync(file, `[scripts]\nsetup = "ok"\n#${'x'.repeat(64 * 1024 - 25)}\n`)
    else if (kind !== 'missing') writeFileSync(file, kind)
  }
  const repo = join(base, 'my-repo')
  mkdirSync(join(repo, '.tr'), { recursive: true })
  writeFileSync(join(repo, '.tr', 'settings.toml'), '[scripts]\nsetup = "npm ci"\narchive = "make clean"\ntest = "npm test"\n')
  git(repo, 'init', '-q', '-b', 'main')
  git(repo, 'add', '.')
  git(repo, 'commit', '-q', '-m', 'init')
  git(repo, 'worktree', 'add', '-q', '-b', 'feature', join(base, 'my-repo-wt'))
}

/** `path` with the temp folder written as `<base>`. */
const rel = (path: string) => path.replace(base, '<base>')

async function compute() {
  makeFolders()
  const out: Record<string, unknown> = {
    hashes: HASHED.map((scripts) => ({ scripts, hash: R.approvalHash(scripts) })),
    limitBytes: Buffer.byteLength(readFileSync(join(base, 'at-the-limit', '.tr', 'settings.toml')))
  }
  for (const lang of ['zh', 'en'] as const) {
    setLang(lang)
    const settings = []
    for (const [name] of FOLDERS) settings.push({ folder: name, out: await R.readRepoSettings(join(base, name)) })
    const prompts = []
    for (const folder of ['plain-folder', 'my-repo', 'my-repo-wt']) {
      asked.length = 0
      const dir = join(base, folder)
      const answer = await handlers.get(IPC.repoScriptsApprove)!({ sender: {} }, dir, 'setup')
      const location = await R.locateRepo(dir)
      const { scripts } = await R.readRepoSettings(location.top)
      expect(asked).toHaveLength(1)
      prompts.push({ folder, key: rel(location.key), scripts, answer, prompt: asked[0] })
    }
    out[lang] = { settings, prompts }
  }
  setLang('zh')
  return out
}

describe('repo-scripts main vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/repo-scripts-main.json is what the TS computes', async () => {
    const now = JSON.stringify(await compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
