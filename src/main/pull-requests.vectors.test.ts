// The pure parts of pull-requests.ts and github-board.ts (main) for the native app's Swift port to replay (PRD §6.21):
// every text of both modules in both languages, and ghLoggedInHosts over gh auth status output. Their gh and git
// calls are replayed by gh-scenarios.vectors.test.ts. Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/pull-requests.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/PullRequestRulesTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import type { Messages } from '@shared/i18n'

/** Every defineMessages table, in the order the modules define them. */
const tables = vi.hoisted(() => [] as Array<Messages<Record<string, string | ((...args: unknown[]) => string)>>>)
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
vi.mock('electron', () => ({
  app: { on: () => {} },
  ipcMain: { handle: () => {}, on: () => {} },
  BrowserWindow: { getAllWindows: () => [], getFocusedWindow: () => null, fromWebContents: () => null }
}))
vi.mock('./workspace-store', () => ({ isProjectRoot: () => true }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/pull-requests-main.json')

const { ghLoggedInHosts } = await import('./pull-requests')
await import('./github-board')
const PR = tables.find((table) => 'pushAndCreate' in table.zh)!
const BOARD = tables.find((table) => 'headUnreadable' in table.zh)!

/** Arguments per function text; a plain string text has none. Several lists: one output each. */
const PR_ARGS: Record<string, unknown[][]> = {
  noDetails: [[7], [1234567]],
  notGitHub: [['origin']],
  noBase: [['main']],
  nothingAhead: [['release/1.0']],
  pushTitle: [['feat', 'origin']],
  pushDetail: [['origin', 'feat']],
  pushFailedWith: [['! [rejected] feat -> feat (fetch first)']],
  createFailed: [['HTTP 422: Validation Failed']],
  exitCode: [[1], [-1]],
  behind: [['origin'], ['origin', 1], ['upstream', 3], ['origin', 0]],
  pushedTo: [['origin/feat']],
  failedWith: [['GitHub 没有合并', 'x y']],
  fetchFailed: [['origin/main', '没有网络']],
  queued: [[7]],
  autoMerge: [[12]],
  alreadyMerged: [[7]],
  notThisPr: [[8]],
  merged: [[1234]]
}
const BOARD_ARGS: Record<string, unknown[][]> = {
  ghExit: [[1], [-1]],
  fetchFailed: [["fatal: couldn't find remote ref refs/pull/7/head"]],
  gitExit: [[128]]
}

function texts(table: (typeof tables)[number], args: Record<string, unknown[][]>) {
  return Object.keys(table.zh).map((key) => {
    const zh = table.zh[key]!
    const en = table.en[key]!
    if (typeof zh === 'string') return { key, args: null, zh, en }
    const lists = args[key]
    if (!lists) throw new Error(`no arguments for ${key}`)
    return { key, outputs: lists.map((list) => ({ args: list, zh: zh(...list), en: (en as (...a: unknown[]) => string)(...list) })) }
  })
}

const AUTH_STATUS = [
  'github.com\n  ✓ Logged in to github.com account t (keyring)\n',
  'github.com\n  ✓ Logged in to github.com account t (keyring)\nghe.corp\n  ✓ Logged in to GHE.Corp account t (keyring)\n',
  'github.com\n  ✓ Logged in to github.com as t (oauth_token)\n',
  'You are not logged into any GitHub hosts. To log in, run: gh auth login\n',
  '  X Failed to log in to github.com account t (keyring)\n  - The token in keyring is invalid.\n',
  'Logged in to  as t ',
  'Logged in to a\tb account x\nLogged in to c account\n',
  'xLogged in to h1 as y Logged in to h2 account z ',
  ''
]

// Cases moved from the issue-watch gh-text vectors (自动领取 PRD F26 calls these functions).
const IW_STATUS = [
  'github.com\n  ✓ Logged in to github.com account me (keyring)\n  - Active account: true',
  'github.com\n  ✓ Logged in to github.com as me (oauth_token)',
  '✓ Logged in to GHE.Example.com account a\n✓ Logged in to github.com account b',
  'Logged in to github.com\taccount me',
  'Logged in to github.com accountme',
  'Logged in to  github.com account me',
  'Logged in to github.com as',
  'Logged in to h1 account Logged in to h2 as x',
  'not logged in',
  ''
]

function compute() {
  return {
    note: 'texts: every message of pull-requests.ts (pr) and github-board.ts (board) in main; a function text lists its outputs per argument list (`behind` with one argument: count undefined)',
    texts: { pr: texts(PR, PR_ARGS), board: texts(BOARD, BOARD_ARGS) },
    ghLoggedInHosts: [...new Set([...AUTH_STATUS, ...IW_STATUS])].map((printed) => ({ printed, out: [...ghLoggedInHosts(printed)] }))
  }
}

describe('pull-requests main vectors', () => {
  it('match the file the Swift tests replay', () => {
    const json = `${JSON.stringify(compute(), null, 1)}\n`
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  })
})
