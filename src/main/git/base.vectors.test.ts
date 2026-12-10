// Inputs and outputs of base.ts and remote.ts's decisions (the texts in both languages, checkoutIn, the fetch argv,
// remoteFor / baseRemoteFor / renamedUpstream over scripted git output) for the native app's Swift port to replay
// (PRD §6.21). Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/git/base.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/GitMainTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import type { Messages } from '@shared/i18n'

/** Every defineMessages table, in the order the modules define them. */
const tables = vi.hoisted(() => [] as Array<Messages<Record<string, (...args: string[]) => string>>>)
vi.mock('@shared/i18n', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@shared/i18n')>()
  return {
    ...actual,
    defineMessages: (messages: Parameters<typeof actual.defineMessages>[0]) => {
      tables.push(messages as (typeof tables)[number])
      return actual.defineMessages(messages)
    }
  }
})

/** The git each call runs, and the scripted stdout of `gitOut` by argv. */
const calls = vi.hoisted(() => [] as Array<{ args: string[]; timeout: number | undefined; env: Record<string, string> | undefined }>)
const outputs = vi.hoisted(() => new Map<string, string>())
vi.mock('./run', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./run')>()
  return {
    ...actual,
    git: async (_cwd: string, args: string[], options: { timeout?: number; env?: Record<string, string> } = {}) => {
      calls.push({ args, timeout: options.timeout, env: options.env })
      return { code: 0, stdout: '', stderr: '' }
    },
    gitOut: async (_cwd: string, args: string[]) => outputs.get(args.join(' ')) ?? '',
    pushEnv: async () => ({ GIT_SSH_COMMAND: 'ssh -o BatchMode=yes' })
  }
})

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-base-main.json')

const base = await import('./base')
const remote = await import('./remote')
const { parseWorktreePorcelain } = await import('@shared/git-worktrees')
const M = tables.find((table) => 'diverged' in table.zh)!

const TEXT_ARGS: Record<string, string[]> = {
  diverged: ['main', 'feat'],
  busy: ['main', 'rebase', 'feat'],
  cannot: ['main', 'fatal: not possible to fast-forward'],
  moved: ['main'],
  statusFailed: ['main', 'fatal: bad object'],
  dirty: ['release/1.0', '功能分支'],
  busyBase: ['main']
}

const PORCELAIN = [
  'worktree /code/app\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/main\n',
  'worktree /code/wt\nHEAD 2222222222222222222222222222222222222222\nbranch refs/heads/feat\n',
  'worktree /code/detached\nHEAD 3333333333333333333333333333333333333333\ndetached\n',
  'worktree /code/bare.git\nbare\n'
].join('\n')

type Upstreams = Record<string, { remote?: string; merge?: string }>
const REMOTES: Array<{ name: string; remotes: string; upstreams: Upstreams; branch: string | null; base: string }> = [
  { name: 'origin only', remotes: 'origin\n', upstreams: {}, branch: 'feat', base: 'main' },
  { name: 'branch on a fork', remotes: 'fork\norigin\n', upstreams: { feat: { remote: 'fork', merge: 'refs/heads/feat' }, main: { remote: 'origin', merge: 'refs/heads/main' } }, branch: 'feat', base: 'main' },
  { name: 'no origin, base upstream', remotes: 'upstream\nmine\n', upstreams: { main: { remote: 'upstream', merge: 'refs/heads/master' } }, branch: 'feat', base: 'main' },
  { name: 'no origin, branch upstream only', remotes: 'a\nb\n', upstreams: { feat: { remote: 'b', merge: 'refs/heads/feat' } }, branch: 'feat', base: 'main' },
  { name: 'only remote', remotes: '  lone  \n\n', upstreams: { feat: { remote: '.', merge: 'refs/heads/main' } }, branch: 'feat', base: 'main' },
  { name: 'none', remotes: '', upstreams: {}, branch: null, base: 'main' },
  { name: 'several, none known', remotes: 'a\nb\n', upstreams: {}, branch: null, base: 'main' },
  { name: 'upstream not a remote', remotes: 'origin\n', upstreams: { main: { remote: 'gone', merge: 'refs/heads/main' } }, branch: 'feat', base: 'main' },
  { name: 'renamed on origin', remotes: 'origin\n', upstreams: { main: { remote: 'origin', merge: 'refs/heads/master' } }, branch: null, base: 'main' },
  { name: 'tag upstream', remotes: 'origin\n', upstreams: { main: { remote: 'origin', merge: 'refs/tags/v1' } }, branch: null, base: 'main' }
]

function script(remotes: string, upstreams: Upstreams): void {
  outputs.clear()
  outputs.set('remote', remotes)
  for (const [branch, up] of Object.entries(upstreams)) {
    if (up.remote !== undefined) outputs.set(`config --get branch.${branch}.remote`, `${up.remote}\n`)
    if (up.merge !== undefined) outputs.set(`config --get branch.${branch}.merge`, `${up.merge}\n`)
  }
}

async function compute() {
  const texts = Object.fromEntries(
    (['zh', 'en'] as const).map((lang) => [lang, Object.fromEntries(Object.entries(TEXT_ARGS).map(([key, args]) => [key, M[lang][key]!(...args)]))])
  )
  const listing = parseWorktreePorcelain(PORCELAIN)
  const checkoutIn = ['main', 'feat', 'gone', '', 'refs/heads/main'].map((branch) => ({ branch, out: base.checkoutIn(listing, branch)?.path ?? null }))
  calls.length = 0
  await base.fetchBase('/code/app', 'origin', 'refs/heads/main', 'refs/remotes/origin/main')
  await base.fetchBase('/code/app', 'up stream', 'refs/heads/release/1.0', 'refs/remotes/up stream/release/1.0')
  const fetch = calls.map((call) => ({ args: call.args, timeout: call.timeout ?? null }))
  const remotes = []
  for (const c of REMOTES) {
    script(c.remotes, c.upstreams)
    remotes.push({
      ...c,
      remotesOf: await remote.remotesOf('/r'),
      remoteFor: await remote.remoteFor('/r', c.branch, c.base),
      remoteForBranchOnly: await remote.remoteFor('/r', c.branch),
      baseRemoteFor: await remote.baseRemoteFor('/r', c.branch, c.base),
      renamedUpstream: await remote.renamedUpstream('/r', c.base, 'origin')
    })
  }
  return {
    note: 'base.ts / remote.ts: texts[lang][key] for TEXT args (`busy` takes base, operation, name); checkoutIn over the porcelain listing; fetch = the argv and timeout of fetchBase(cwd, remote, remoteRef, tracking) for (origin, refs/heads/main, refs/remotes/origin/main) and (up stream, refs/heads/release/1.0, refs/remotes/up stream/release/1.0); remotes: `git remote` prints `remotes`, `git config --get branch.<b>.remote|merge` print `upstreams`',
    textArgs: TEXT_ARGS,
    texts,
    porcelain: PORCELAIN,
    checkoutIn,
    fetch,
    remotes
  }
}

describe('git base vectors', () => {
  it('match the file the Swift tests replay', async () => {
    const json = `${JSON.stringify(await compute(), null, 2)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
