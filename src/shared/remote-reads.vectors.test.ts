// The JSON the phone reads for main's answers to its read requests (PRD F22: `newSession.info`, `board.list`,
// `board.detail`, `git.changes`, `file.read`), as `JSON.stringify` writes NewSessionInfo, BoardProject,
// BoardDetailResult, GitChanges and FilePreview: undefined fields left out, null kept, keys in the order main builds them. The native app's RemoteReads
// encoders write the same text (mac/WaviPackage/Tests/WaviKitTests/RemoteReadsTests.swift replays it).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/remote-reads.vectors.test.ts` writes the file after a deliberate change.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { GitChanges } from './git-graph/log'
import { parseDetail, parseIssueList, parsePrList, type BoardDetailResult, type BoardProject } from './github-board'
import type { NewSessionInfo } from './new-session'
import type { FilePreview } from './worktree-files'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-reads.json')

const wire = (value: unknown): unknown => JSON.parse(JSON.stringify(value))

const repo = { host: 'github.com', owner: 'acme', name: 'web' }

const INFOS: NewSessionInfo[] = [
  // worktree-create.ts's `none`.
  {
    repo: false,
    currentBranch: null,
    defaultBranch: null,
    branches: [],
    prefix: '',
    worktreesDir: '',
    takenFolders: [],
    includeFiles: [],
    includeCount: 0,
    hasSetup: false
  },
  {
    repo: true,
    currentBranch: 'main',
    defaultBranch: 'main',
    branches: [
      { name: 'main', remote: false, worktreePath: '/Users/me/acme', inMainCheckout: true },
      { name: 'feat/x', remote: false, worktreePath: '/Users/me/.tr/worktrees/acme/x', inMainCheckout: false },
      { name: 'wip', remote: false, worktreePath: null, inMainCheckout: false },
      { name: 'origin/main', remote: true, worktreePath: null, inMainCheckout: false }
    ],
    prefix: 'me/',
    worktreesDir: '/Users/me/.tr/worktrees/acme',
    takenFolders: ['x', '登录'],
    includeFiles: ['.env.local'],
    includeCount: 3,
    hasSetup: true
  }
]

const ISSUES = [
  { number: 7, title: 'Crash on start', url: 'https://github.com/acme/web/issues/7', author: { login: 'ann' }, labels: [{ name: 'bug' }], comments: [{}, {}], updatedAt: '2026-11-02T08:00:00Z' },
  { number: 8, title: '中文标题', url: 'http://not-https', author: null, labels: [], comments: 0, updatedAt: 'never' }
]
const PRS = [
  {
    number: 140,
    title: 'Add the board',
    url: 'https://github.com/acme/web/pull/140',
    author: { login: 'bo' },
    labels: [{ name: 'ui' }, { name: 'p1' }],
    comments: [],
    updatedAt: '2026-11-03T09:30:00Z',
    isDraft: true,
    reviewDecision: 'CHANGES_REQUESTED',
    reviewRequests: [{ login: 'Me' }],
    statusCheckRollup: [
      { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'FAILURE' },
      { __typename: 'CheckRun', name: 'lint', status: 'COMPLETED', conclusion: 'SUCCESS' },
      { __typename: 'StatusContext', context: 'ci/build', state: 'PENDING' }
    ]
  },
  { number: 141, title: 'Docs', url: 'https://github.com/acme/web/pull/141', author: { login: 'cy' }, labels: [], comments: [], updatedAt: '2026-11-04T00:00:00Z', reviewDecision: '', statusCheckRollup: [] }
]

const PROJECTS: BoardProject[] = [
  { state: 'ok', repo, issues: parseIssueList(ISSUES), prs: parsePrList(PRS, 'me') },
  { state: 'ok', repo: { host: 'git.acme.dev', owner: 'team', name: 'svc' }, issues: [], prs: [] },
  { state: 'not-github' },
  { state: 'error', message: 'gh: HTTP 502' }
]

const issueDetail = parseDetail(
  'issue',
  {
    number: 7,
    title: 'Crash on start',
    url: 'https://github.com/acme/web/issues/7',
    state: 'OPEN',
    author: { login: 'ann' },
    createdAt: '2026-11-01T10:00:00Z',
    labels: [{ name: 'bug' }],
    assignees: [{ login: 'me' }],
    body: 'It crashes.\n\nSteps: open it.',
    comments: [{ author: { login: 'bo' }, createdAt: '2026-11-01T11:00:00Z', body: 'Same here' }]
  },
  repo
)
const prDetail = parseDetail(
  'pr',
  {
    number: 140,
    title: 'Add the board',
    url: 'https://github.com/acme/web/pull/140',
    state: 'MERGED',
    author: { login: 'bo' },
    createdAt: '2026-11-02T10:00:00Z',
    labels: [],
    assignees: [],
    body: '',
    comments: [],
    isDraft: false,
    headRefName: 'feat/board',
    baseRefName: 'main',
    isCrossRepository: true,
    additions: 120,
    deletions: 4,
    changedFiles: 6,
    reviewDecision: 'APPROVED',
    statusCheckRollup: [
      { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS', startedAt: '2026-11-02T10:01:00Z', completedAt: '2026-11-02T10:05:00Z' },
      { __typename: 'StatusContext', context: 'ci/build', state: 'PENDING' }
    ]
  },
  repo
)
const DETAILS: BoardDetailResult[] = [
  { ok: true, detail: issueDetail! },
  { ok: true, detail: prDetail! },
  { ok: false, message: 'gh: not found' }
]

const CHANGES: GitChanges[] = [
  // git-graph.ts without a base: no committed list.
  { branch: null, base: null, baseRef: null, ahead: 0, behind: 0, uncommitted: [], untrackedOmitted: 0, committed: [], head: null },
  {
    branch: 'feat/x',
    base: 'main',
    baseRef: 'refs/heads/main',
    ahead: 2,
    behind: 1,
    uncommitted: [
      { path: 'src/a.ts', status: 'M', added: 3, removed: 1 },
      { path: 'img.png', status: 'A', added: null, removed: null },
      { path: 'new.txt', status: 'A', added: 4, removed: 0, untracked: true },
      { path: 'vendor/', status: 'A', added: null, removed: null, untracked: true, nested: true },
      { path: 'big.bin', status: 'A', added: null, removed: null, untracked: true, tooLarge: true }
    ],
    untrackedOmitted: 12,
    committed: [
      { path: 'src/b.ts', oldPath: 'src/old-b.ts', status: 'R', added: 0, removed: 0 },
      { path: 'gone.md', status: 'D', added: 0, removed: 9 },
      { path: 'both.ts', status: 'U', added: 1, removed: 1 }
    ],
    head: '0123456789abcdef0123456789abcdef01234567'
  }
]

const FILES: FilePreview[] = [{ kind: 'text', text: 'line 1\n中文 2\n' }, { kind: 'binary' }, { kind: 'too-large' }, { kind: 'missing' }]

function compute() {
  return {
    newSessionInfo: INFOS.map(wire),
    boardProject: PROJECTS.map(wire),
    boardDetail: DETAILS.map(wire),
    changes: CHANGES.map(wire),
    filePreview: FILES.map(wire)
  }
}

describe('remote reads vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-reads.json is what the TS writes', () => {
    expect(issueDetail).not.toBeNull()
    expect(prDetail).not.toBeNull()
    const now = JSON.stringify(compute(), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
