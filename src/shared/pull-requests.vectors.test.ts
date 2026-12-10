// Inputs and outputs of pull-requests.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this test
// in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/pull-requests.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/PullRequestsTests.swift.
//
// Inputs: the fixtures of pull-requests.test.ts, the gh JSON shapes of src/main/pull-requests.test.ts (prJson,
// detailsJson), gh's real signed-out output (gh 2.92.0 with an empty GH_CONFIG_DIR) and edges of each rule. Optional
// fields the TS leaves out are written as the Swift value has them: `draft` / `pushApproved` false, `untracked` false.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import type { ChecksSummary, PrDetails, PrStatus, PullRequestInfo } from './pull-requests'
import { hasLoneSurrogate, packRuns, swiftStrings, withoutRepeatedCases } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/pull-requests.json')

type Prs = typeof import('./pull-requests')
let P: Prs
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  P = await import('./pull-requests')
  ;({ setLang } = await import('./i18n'))
})

function inLang<T>(lang: Lang, fn: () => T): T {
  setLang(lang)
  try {
    return fn()
  } finally {
    setLang('zh')
  }
}
/** The output in both languages. */
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })

// ── fixtures ────────────────────────────────────────────────────────────────────────────────────────────────────

const run = (name: string, status: string, conclusion: string | null, job = 2) => ({
  __typename: 'CheckRun',
  name,
  status,
  conclusion,
  detailsUrl: `https://github.com/acme/widget/actions/runs/1${job}/job/${job}`
})

const ROLLUPS: unknown[] = [
  [
    run('test', 'COMPLETED', 'FAILURE', 7),
    run('lint', 'COMPLETED', 'SUCCESS'),
    run('docs', 'COMPLETED', 'SKIPPED'),
    run('e2e', 'IN_PROGRESS', null),
    { __typename: 'StatusContext', context: 'ci/circle', state: 'ERROR', targetUrl: 'https://circleci.com/x' },
    { __typename: 'StatusContext', context: 'deploy', state: 'PENDING' }
  ],
  [run('a', 'QUEUED', null), run('b', 'COMPLETED', 'SUCCESS')],
  [run('a', 'COMPLETED', 'NEUTRAL'), run('b', 'COMPLETED', 'SUCCESS')],
  [],
  null,
  'nope',
  { a: 1 },
  [run('test', 'COMPLETED', 'FAILURE'), run('lint', 'COMPLETED', 'SUCCESS')],
  [run('a', 'COMPLETED', 'SUCCESS')],
  // names: missing, blank, controls and escapes, long, cut inside a surrogate pair; verdict case and odd values
  [
    { __typename: 'CheckRun', status: 'completed', conclusion: 'failure' },
    { __typename: 'CheckRun', name: '   ', status: 'COMPLETED', conclusion: 'cancelled' },
    { __typename: 'CheckRun', name: '\u001b[31mred\u001b[0m\ttab\u0007', status: 'COMPLETED', conclusion: 'TIMED_OUT' },
    { __typename: 'CheckRun', name: 'n'.repeat(200), status: 'COMPLETED', conclusion: 'ACTION_REQUIRED' },
    { __typename: 'CheckRun', name: `${'é'.repeat(119)}😀tail`, status: 'COMPLETED', conclusion: 'STARTUP_FAILURE' },
    { __typename: 'CheckRun', name: 'num', status: 7, conclusion: 'SUCCESS' },
    { __typename: 'CheckRun', name: 'stale', status: 'COMPLETED', conclusion: 'STALE' },
    { __typename: 'StatusContext', context: 42, state: 'failure' },
    { __typename: 'StatusContext', context: 'ok', state: 'success' },
    { __typename: 'StatusContext', name: 'not a context name', state: 'SUCCESS' },
    { name: 'no typename', status: 'COMPLETED', conclusion: 'ERROR' },
    'string item',
    null,
    [1]
  ],
  // more than 3 failing (the label lists three), and > 500 entries (only the first 500 count)
  ['a', 'b', 'c', 'd', 'e'].map((n) => run(n, 'COMPLETED', 'FAILURE')),
  Array.from({ length: 520 }, (_, i) => run(`c${i}`, i % 3 === 0 ? 'IN_PROGRESS' : 'COMPLETED', 'SUCCESS'))
]

const TIMED_ROLLUP = [
  { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'SUCCESS', startedAt: '2026-10-21T01:00:00Z', completedAt: '2026-10-21T01:04:30.5Z' },
  { __typename: 'CheckRun', name: 'lint', status: 'IN_PROGRESS', conclusion: null, startedAt: '2026-10-21T01:00:00+02:00', completedAt: '0001-01-01T00:00:00Z' },
  { __typename: 'CheckRun', name: 'odd', status: 'QUEUED', startedAt: 12345, completedAt: 'not a date' },
  { __typename: 'StatusContext', context: 'ci', state: 'FAILURE', startedAt: '2026-10-21T01:00:00Z' },
  { __typename: 'CheckRun', name: 'date only', status: 'COMPLETED', conclusion: 'FAILURE', startedAt: '2026-10-21', completedAt: '1970-01-01T00:00:00Z' }
]

const pr = (number: unknown, state: string, extra: Record<string, unknown> = {}) => ({
  number,
  state,
  isDraft: false,
  url: `https://github.com/acme/widget/pull/${String(number)}`,
  title: `PR ${String(number)}`,
  isCrossRepository: false,
  headRepositoryOwner: { login: 'acme' },
  statusCheckRollup: [],
  ...extra
})

/** src/main/pull-requests.test.ts prJson, parsed. */
const prJson = (overrides: Record<string, unknown> = {}) => [
  {
    number: 7,
    state: 'OPEN',
    isDraft: false,
    url: 'https://github.com/acme/widget/pull/7',
    title: '导航吸顶',
    isCrossRepository: false,
    headRepositoryOwner: { login: 'acme' },
    statusCheckRollup: [
      { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'FAILURE', detailsUrl: 'https://github.com/acme/widget/actions/runs/11/job/22' },
      { __typename: 'CheckRun', name: 'lint', status: 'COMPLETED', conclusion: 'SUCCESS', detailsUrl: 'https://github.com/acme/widget/actions/runs/11/job/23' }
    ],
    ...overrides
  }
]

const OID = 'a'.repeat(40)
const PICKS: { raw: unknown; headOwner?: string | null }[] = [
  { raw: [pr(9, 'CLOSED'), pr(8, 'OPEN', { isDraft: true })] },
  { raw: [pr(9, 'MERGED'), pr(3, 'CLOSED')] },
  { raw: [] },
  { raw: 'nope' },
  { raw: null },
  { raw: [pr(5, 'OPEN', { isCrossRepository: true })] },
  { raw: [pr(5, 'OPEN'), pr(6, 'OPEN', { isCrossRepository: true, headRepositoryOwner: { login: 'Jacob' } })], headOwner: 'jacob' },
  { raw: [pr(5, 'OPEN', { headRepositoryOwner: null })], headOwner: 'acme' },
  { raw: [pr(5, 'OPEN', { headRepositoryOwner: { login: 7 } })], headOwner: 'acme' },
  { raw: [{ number: 'x' }, pr(0, 'OPEN'), pr(2, 'OPEN', { url: 'javascript:alert(1)' })] },
  { raw: [pr(1.5, 'OPEN'), pr(-3, 'OPEN'), pr(2 ** 53, 'OPEN'), pr(4, 'open'), pr(4, 'DRAFT')] },
  { raw: [pr(3, 'OPEN', { url: 'https://github.com/a b' }), pr(4, 'OPEN', { url: `https://x/${'p'.repeat(2050)}` }), pr(5, 'OPEN', { url: 7 })] },
  { raw: [pr(3, 'OPEN', { isDraft: 'yes' }), pr(4, 'CLOSED', { isDraft: true })] },
  { raw: [pr(3, 'CLOSED', { headRefOid: OID }), pr(4, 'MERGED', { headRefOid: 'A'.repeat(40) }), pr(5, 'MERGED', { headRefOid: 'b'.repeat(64) })] },
  { raw: [pr(6, 'OPEN', { headRefOid: 'c'.repeat(39) }), pr(7, 'OPEN', { headRefOid: 'd'.repeat(65) })] },
  { raw: prJson() },
  { raw: prJson({ isDraft: true }) },
  { raw: prJson({ state: 'MERGED', headRefOid: OID }) },
  { raw: prJson({ state: 'CLOSED', headRefOid: OID, statusCheckRollup: [] }) },
  { raw: [pr(12, 'OPEN', { statusCheckRollup: ROLLUPS[9] })] },
  { raw: ['x', null, 3, pr(8, 'MERGED')] }
]

const REMOTE_URLS = [
  'git@github.com:acme/widget.git',
  'https://github.com/acme/widget.git',
  'https://jacob@github.com/acme/widget/',
  'ssh://git@github.com:22/acme/widget',
  'git@ghe.corp.example:team/svc.git',
  '/tmp/bare.git',
  'file:///tmp/bare.git',
  'https://github.com/acme',
  'https://github.com/acme/widget/tree/main',
  'git@github.com:-x/--upload-pack',
  '  git@GitHub.COM:Acme/Widget.git  ',
  'git://github.com/acme/widget',
  'git+ssh://git@github.com/acme/widget.git',
  'http://github.com/acme/widget',
  'github.com:acme/widget',
  'git@github.com:/acme/widget',
  'git@github.com:acme/widget.git.git',
  'git@github.com:acme/widget///',
  'git@github.com:acme/..',
  'git@github.com:acme/.',
  'git@github.com:acme/.github',
  'git@github.com:acme/wid get',
  'https://user:pw@github.com/acme/widget',
  'https://github.com:443/acme/widget',
  'https://github.com:x/acme/widget',
  'git@host_name:acme/widget',
  `git@github.com:${'o'.repeat(100)}/widget`,
  `git@github.com:${'o'.repeat(101)}/widget`,
  'C:\\repos\\widget',
  'c:/repos/widget',
  'git@github.com:acme/widget@v2',
  'ftp://github.com/acme/widget',
  '',
  'origin'
]

const GH_CONFIG = [
  'remote.upstream.gh-resolved base\n',
  '',
  'remote.origin.url git@github.com:a/b.git\nremote.origin.gh-resolved base\n',
  '  remote.my.fork.gh-resolved   base  \n',
  'remote.x.gh-resolved\n',
  'remote..gh-resolved base',
  'remote.a.gh-resolved base\nremote.b.gh-resolved base'
]

// Cases moved from the issue-watch gh-text vectors (自动领取 PRD F26 calls these functions).
const IW_STRIP = [
  'plain text',
  'tab\there\nnewline kept\r carriage',
  '\u0000\u0001\u001f\u007f\u0080\u009f ',
  '\u001b[31mred\u001b[0m',
  '\u001b[1;31;48;5;200mbold\u001b[m done',
  '\u001b[?25l hidden cursor \u001b[?25h',
  '\u001b[ 1 q space intermediate',
  '\u001b[12',
  '\u001b[12\u0001x',
  '\u001b[',
  '\u001b',
  'a\u001bb',
  '\u001b]8;;https://example.com\u0007link\u001b]8;;\u0007',
  '\u001b]0;title\u001b\\after',
  '\u001b]0;unterminated',
  '\u001b]0;esc inside\u001bx rest',
  '\u001b]',
  '\u001bM reverse index',
  '\u001b\\ string terminator',
  '\u001b] bracket',
  '\u001b_ underscore \u001b^ caret \u001b@ at \u001bZ zed',
  '\u001b[ bracket alone',
  '\u001ba lower letter',
  '\u001b\u001b[31mdouble',
  '中文\u001b[32m绿色\u001b[0m 😀',
  '\u009b31m C1 CSI is a control'
]

const IW_RATE = [
  'API rate limit exceeded for user',
  'You have exceeded a secondary rate limit',
  'SECONDARY RATE limit',
  'abuse detection mechanism',
  'HTTP 429: Too Many Requests',
  'http 429',
  'HTTP 4290',
  'ratelimit',
  'rate-limit',
  '',
  'all good'
]

const IW_SIGNED_OUT = [
  'You are not logged into any GitHub hosts. To log in, run: gh auth login',
  'To get started with GitHub CLI, please run:  gh auth login',
  'HTTP 401: Bad credentials (https://api.github.com/graphql)',
  'authentication required',
  'The token in default is invalid.',
  'token in keyring is invalid',
  'token is invalid',
  'tokenX invalid',
  'token  invalid',
  'token \n invalid',
  'token x y invalid',
  'TOKEN abc IS INVALID',
  'token abc invalidated',
  'error connecting to api.github.com: dial tcp: lookup api.github.com: no such host — run gh auth login',
  'Post "https://api.github.com/graphql": net/http: request canceled (Client.Timeout exceeded) gh auth login',
  'connection reset by peer; not logged in',
  'connection refused',
  'could not resolve host',
  'network is unreachable, HTTP 401',
  'Timed out waiting; bad credentials',
  'some other failure',
  ''
]

const IW_REMOTES = [
  'git@github.com:acme/widget.git',
  'git@github.com:acme/widget',
  'github.com:acme/widget.git',
  'https://github.com/acme/widget.git',
  'https://github.com/acme/widget',
  'https://github.com/acme/widget/',
  'https://github.com/acme/widget.git/',
  'https://user:token@github.com/acme/widget.git',
  'https://user@github.com:443/acme/widget.git',
  'ssh://git@github.com/acme/widget.git',
  'ssh://git@github.com:22/acme/widget.git',
  'git://github.com/acme/widget.git',
  'git+ssh://git@github.com/acme/widget.git',
  'http://GitHub.Example.COM/Org/Repo',
  'ftp://github.com/acme/widget',
  'HTTPS://github.com/acme/widget',
  '  https://github.com/acme/widget.git  \n',
  '/local/path/repo.git',
  '../relative/repo',
  'file:///local/repo.git',
  'https://github.com/acme',
  'https://github.com/acme/widget/extra',
  'https://github.com/acme/.',
  'https://github.com/acme/..',
  'https://github.com/-acme/widget',
  'https://github.com/acme/wid get',
  'https://github.com:abc/acme/widget',
  'https://github.com:/acme/widget',
  'https://@github.com/acme/widget',
  'https://a@b@github.com/acme/widget',
  'git@github.com:/acme/widget',
  'git@host:',
  'host:acme/widget',
  'gh_host.com:acme/widget',
  'a@b@host:acme/widget',
  'https://github.com/acme/widget.git.git',
  'https://github.com/acme/widget\nx',
  'https://github.com/acme/widget.GIT',
  `https://${'h'.repeat(254)}/acme/widget`,
  `https://github.com/acme/${'n'.repeat(101)}`,
  'https://exämple.com/acme/widget',
  ''
]

const IW_RESOLVED = [
  'remote.origin.gh-resolved base',
  'remote.upstream.gh-resolved base\nremote.origin.url x',
  'remote.origin.url x\nremote.fork.gh-resolved other',
  '  remote.a.b.gh-resolved   base  ',
  'remote.x.gh-resolved.gh-resolved base',
  'remote.x.gh-resolved',
  'remote..gh-resolved base',
  'remote.origin.gh-resolvedbase',
  'remote.origin.gh-resolved\tbase',
  'REMOTE.origin.gh-resolved base',
  'remote.or\rigin.gh-resolved base',
  'remote.中文.gh-resolved base',
  ''
]

const union = (...lists: string[][]): string[] => [...new Set(lists.flat())]

const info = (state: PullRequestInfo['state'], checks: ChecksSummary['state']): PullRequestInfo => ({
  number: 1,
  state,
  url: 'https://github.com/a/b/pull/1',
  checks: { state: checks, total: 1, passed: 0, pending: 0, failing: [] }
})

const GH_OUTPUTS = [
  'GraphQL: API rate limit exceeded for user ID 1.',
  'HTTP 404: Not Found',
  'You are not logged into any GitHub hosts. To log in, run: gh auth login',
  'error connecting to api.github.com: dial tcp: lookup api.github.com: no such host',
  'You have exceeded a secondary rate limit',
  'HTTP 429: Too Many Requests',
  'abuse detection mechanism',
  'HTTP 401: Bad credentials (https://api.github.com/graphql)\nTry authenticating with:  gh auth login',
  'authentication required',
  'The token in GH_TOKEN is invalid.',
  'the token  invalid',
  'BAD CREDENTIALS',
  'gh auth login: Timed out waiting',
  'connection reset by peer; gh auth login',
  'Could not resolve host: api.github.com',
  // gh 2.92.0, GH_CONFIG_DIR empty, GH_TOKEN / GITHUB_TOKEN unset (real output)
  'To get started with GitHub CLI, please run:  gh auth login\nAlternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.\n',
  'GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)',
  'GraphQL: Resource protected by organization SAML enforcement.',
  'HTTP 502: Bad Gateway',
  ''
]

const P1 = { root: '/a', worktree: '/a/w' }
const TARGETS: unknown[] = [
  [P1],
  [{ root: 'a', worktree: '/w' }],
  'x',
  [],
  [P1, { root: '/b', worktree: '/b/w', extra: 1 }],
  [P1, null],
  [{ root: '/a', worktree: `/${'w'.repeat(4096)}` }],
  [{ root: '/a', worktree: `/${'w'.repeat(4094)}` }],
  [{ root: '/a\0', worktree: '/w' }],
  Array.from({ length: 1001 }, () => P1),
  { root: '/a', worktree: '/w' }
]

const WHERE = { root: '/r', worktree: '/r/w', title: 't' }
const CREATES: unknown[] = [
  { root: '/a', worktree: '/w', title: 't' },
  { root: '/a', worktree: '/w\0', title: 't' },
  { ...WHERE, body: 'b', draft: true, pushApproved: true },
  { ...WHERE, draft: false },
  { ...WHERE, body: 'x'.repeat(60_001) },
  { ...WHERE, body: 'x'.repeat(60_000) },
  { ...WHERE, draft: 'yes' },
  { ...WHERE, body: null },
  { ...WHERE, draft: null },
  { ...WHERE, pushApproved: 'yes' },
  { ...WHERE, title: 7 },
  { ...WHERE, title: 'x'.repeat(4097) },
  { ...WHERE, title: '' },
  null,
  []
]

const HEAD = 'f'.repeat(40)
const CLOSE = { root: '/r', worktree: '/r/w', number: 7, branch: 'feat', head: HEAD, deleteRemoteBranch: true }
const CLOSES: unknown[] = [
  CLOSE,
  { ...CLOSE, deleteRemoteBranch: false },
  { ...CLOSE, head: 'F'.repeat(40) },
  { ...CLOSE, head: 'f'.repeat(64) },
  { ...CLOSE, head: 'f'.repeat(50) },
  { ...CLOSE, number: 0 },
  { ...CLOSE, number: 1.5 },
  { ...CLOSE, number: '7' },
  { ...CLOSE, branch: '' },
  { ...CLOSE, branch: 'b'.repeat(1025) },
  { ...CLOSE, branch: 'b'.repeat(1024) },
  { ...CLOSE, deleteRemoteBranch: 'yes' },
  { ...CLOSE, root: 'r' },
  'x'
]

const SHAS = ['a'.repeat(40), 'a'.repeat(64), 'a'.repeat(41), 'A'.repeat(40), `${'a'.repeat(39)}g`, '', '0123456789abcdef0123456789abcdef01234567']

const MESSAGES = [
  '  Fix\r\n\n\n\n\nbody\u0007 \t\n',
  'Fix nav\n\nbody',
  ' \n ',
  'one\rtwo\r\nthree',
  '\u0000\u0008\u000b\u001f\u007f\u0085\u009f\u00a0kept',
  'tabs\tstay\t\n  indented',
  '\n\n\nlead\n\n\n\n\n\n\nend\n\n\n\n',
  'x\u2028y',
  ''
]

const OK_COMMIT = { root: '/r', worktree: '/r/wt', message: 'Fix', paths: ['a.ts', 'src/b.ts', 'a.ts'] }
const COMMITS: unknown[] = [
  OK_COMMIT,
  ...[[], ['../x'], ['/etc/hosts'], ['a//b'], ['./a'], ['a\0b'], [1], ['a/'], ['a/.'], ['.hidden/x'], ['...'], [`${'p'.repeat(4097)}`]].map((paths) => ({ ...OK_COMMIT, paths })),
  { ...OK_COMMIT, message: ' \n ' },
  { ...OK_COMMIT, root: 'relative' },
  { ...OK_COMMIT, message: 'x'.repeat(64 * 1024 + 1) },
  { ...OK_COMMIT, message: '  Fix\r\n\n\n\n\nbody\u0007 ' },
  { ...OK_COMMIT, paths: Array.from({ length: 5001 }, (_, i) => `f${i}`) },
  { ...OK_COMMIT, paths: 'a.ts' },
  { ...OK_COMMIT, message: 7 }
]

const STATUSES = [
  ['R  new.ts', 'old.ts', ' M b.ts', '?? n.txt', ' D gone.ts', 'UU c.ts', 'AA both.ts', '!! ignored', ''].join('\0'),
  ['C  copy.ts', 'src.ts', 'RM moved.ts', 'from.ts', 'DD dd.ts', 'AU au.ts', 'UD ud.ts', 'A  added.ts', 'AM am.ts', 'MD md.ts', ' A ita.ts', 'D  staged.ts', 'T  type.ts', ''].join('\0'),
  ['M  Zeta.ts', 'M  alpha.ts', 'M  Ä.ts', 'M  ä.ts', 'M  😀.ts', 'M  ﬀ.ts', 'M  b c.ts', ''].join('\0'),
  ['M', 'MM', 'MMxy', 'M  ', 'M  a', 'R  last.ts'].join('\0'),
  '',
  '!! only-ignored\0'
]

const EVIDENCE = [null, undefined, '', '这一轮的检查：测试 ✓', '  \u001b[32mok\u001b[0m\n  ', '\u0007']
const BODIES: [string, string][] = [
  ['- Make nav sticky', '<!-- wavi -->\n这一轮的检查：测试 ✓\n<!-- /wavi -->'],
  ['- Make nav sticky\n\n<!-- wavi -->\n这一轮的检查：测试 ✓\n<!-- /wavi -->', '<!-- wavi -->\n这一轮的检查：测试 ✗\n<!-- /wavi -->'],
  ['- Make nav sticky\n\n<!-- wavi -->\n这一轮的检查：测试 ✓\n<!-- /wavi -->', ''],
  ['', 'block'],
  ['', ''],
  ['  \n', 'block'],
  ['<!-- /wavi --> before <!-- wavi -->', 'b'],
  ['a <!-- wavi --> mid <!-- /wavi --> z  ', ''],
  ['a <!-- wavi --> first <!-- /wavi --> b <!-- wavi --> second <!-- /wavi -->', 'n'],
  ['body \u3000', 'x']
]

const TITLES: [string, string][] = [
  ['  导航\n吸顶 ', 'jacob/nav'],
  ['\u0007', 'jacob/nav'],
  ['', 'feat'],
  ['a\u00a0\u2003b\ufeffc\u3000d', 'feat'],
  ['x'.repeat(300), 'feat'],
  [`${'x'.repeat(255)}😀`, 'feat'],
  ['\u001b[1mbold\u001b[0m\u0085next', 'feat'],
  [' \t ', 'feat']
]

const SUBJECTS: string[][] = [
  ['Make nav sticky', '', 'Test nav'],
  Array.from({ length: 102 }, (_, i) => `c${i}`),
  Array.from({ length: 101 }, (_, i) => `c${i}`),
  Array.from({ length: 100 }, (_, i) => (i === 0 ? '' : `c${i}`)),
  [],
  ['  \u001b[31mred\u001b[0m  ', 's'.repeat(250), `${'s'.repeat(199)}😀`]
]

const CREATED = [
  'Creating pull request…\nhttps://github.com/acme/widget/pull/7\n',
  'nothing',
  'https://github.com/a/b/pull/1\nhttps://github.com/a/b/pull/22\n',
  '  https://github.com/a/b/pull/3?x=1  ',
  'https://github.com/a/b/pull/1234567890',
  'https://github.com/a/b/pull/123456789#issue',
  'https://github.com/a/b/pulls/4',
  'https://github.com/a/b/pull/5x',
  'https://ghe.corp/a/b/pull/6/files',
  `https://x/${'p'.repeat(2050)}`,
  'https://github.com/a b/pull/7',
  'http://github.com/a/b/pull/8',
  'https://github.com/a/b/pull/0012'
]

const details: PrDetails = {
  headOid: OID,
  reviewDecision: null,
  mergeState: 'clean',
  inMergeQueue: false,
  autoMerge: null,
  required: { total: 1, failing: [], pending: 0 },
  threads: 0,
  repo: { autoMergeAllowed: false, deleteBranchOnMerge: false, methods: ['squash'], defaultMethod: 'squash' },
  viewer: 'jacob'
}
const OPEN_PR: PullRequestInfo = { number: 7, state: 'open', url: 'https://github.com/a/b/pull/7', checks: { state: 'passing', total: 1, passed: 1, pending: 0, failing: [] }, details }

const rawDetails = (prFields: Record<string, unknown> = {}, repo: Record<string, unknown> = {}) => ({
  data: {
    viewer: { login: 'jacob' },
    repository: {
      autoMergeAllowed: true,
      deleteBranchOnMerge: true,
      squashMergeAllowed: false,
      mergeCommitAllowed: true,
      rebaseMergeAllowed: true,
      viewerDefaultMergeMethod: 'SQUASH',
      ...repo,
      pullRequest: {
        headRefOid: OID,
        reviewDecision: 'CHANGES_REQUESTED',
        mergeStateStatus: 'HAS_HOOKS',
        isInMergeQueue: false,
        autoMergeRequest: { mergeMethod: 'REBASE' },
        commits: {
          nodes: [
            {
              commit: {
                statusCheckRollup: {
                  contexts: {
                    nodes: [
                      { __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: 'FAILURE', isRequired: true },
                      { __typename: 'StatusContext', context: 'ci/build', state: 'PENDING', isRequired: true },
                      { __typename: 'CheckRun', name: 'optional', status: 'COMPLETED', conclusion: 'FAILURE', isRequired: false }
                    ]
                  }
                }
              }
            }
          ]
        },
        reviewThreads: { nodes: [{ isResolved: false }, { isResolved: true }] },
        ...prFields
      }
    }
  }
})

/** src/main/pull-requests.test.ts detailsJson, parsed. */
const detailsJson = (o: { headOid: string; autoMergeAllowed?: boolean; requiredState?: string; threads?: unknown[]; inMergeQueue?: boolean }) => ({
  data: {
    viewer: { login: 'jacob' },
    repository: {
      autoMergeAllowed: o.autoMergeAllowed ?? false,
      deleteBranchOnMerge: false,
      squashMergeAllowed: true,
      mergeCommitAllowed: true,
      rebaseMergeAllowed: false,
      viewerDefaultMergeMethod: 'SQUASH',
      pullRequest: {
        id: 'PR_kw7',
        headRefOid: o.headOid,
        reviewDecision: 'REVIEW_REQUIRED',
        mergeStateStatus: 'BLOCKED',
        isInMergeQueue: o.inMergeQueue ?? false,
        autoMergeRequest: null,
        commits: { nodes: [{ commit: { statusCheckRollup: { contexts: { nodes: [{ __typename: 'CheckRun', name: 'test', status: 'COMPLETED', conclusion: o.requiredState ?? 'SUCCESS', isRequired: true }] } } } }] },
        reviewThreads: { nodes: o.threads ?? [] },
        comments: { nodes: [] },
        reviews: { nodes: [] }
      }
    }
  }
})

const DETAILS: unknown[] = [
  rawDetails(),
  { data: null },
  rawDetails({ headRefOid: 'nope' }),
  { errors: [{ message: 'x' }] },
  detailsJson({ headOid: OID }),
  detailsJson({ headOid: 'f'.repeat(40), autoMergeAllowed: true, requiredState: 'FAILURE', inMergeQueue: true, threads: [{ isResolved: false }, { isResolved: false }, 'x', null] }),
  detailsJson({ headOid: 'b'.repeat(64), requiredState: 'IN_PROGRESS' }),
  rawDetails({ reviewDecision: 'APPROVED', mergeStateStatus: 'clean', autoMergeRequest: { mergeMethod: 'OCTOPUS' } }),
  rawDetails({ reviewDecision: 'REVIEW_REQUIRED', mergeStateStatus: 'WEIRD', autoMergeRequest: {} }),
  rawDetails({ reviewDecision: null, mergeStateStatus: null, autoMergeRequest: null, isInMergeQueue: 'true' }),
  rawDetails({ commits: { nodes: [] }, reviewThreads: null }),
  rawDetails({
    commits: {
      nodes: [
        {
          commit: {
            statusCheckRollup: {
              contexts: {
                nodes: [
                  { __typename: 'CheckRun', status: 'COMPLETED', conclusion: 'FAILURE', isRequired: true },
                  { __typename: 'StatusContext', context: '  \u001b[1mci\u001b[0m  ', state: 'ERROR', isRequired: true },
                  { __typename: 'CheckRun', name: 'n'.repeat(130), status: 'COMPLETED', conclusion: 'cancelled', isRequired: true },
                  { __typename: 'CheckRun', name: 'q', status: 'QUEUED', isRequired: true },
                  { __typename: 'CheckRun', name: 'ok', status: 'COMPLETED', conclusion: 'SKIPPED', isRequired: true },
                  { __typename: 'CheckRun', name: 'maybe', status: 'COMPLETED', conclusion: 'FAILURE', isRequired: 'true' },
                  null
                ]
              }
            }
          }
        }
      ]
    }
  }),
  rawDetails({}, { autoMergeAllowed: 'yes', deleteBranchOnMerge: 1, squashMergeAllowed: true, viewerDefaultMergeMethod: 'REBASE' }),
  { data: { viewer: { login: `  ${'v'.repeat(120)}\u0007 ` }, repository: rawDetails().data.repository } },
  { data: { viewer: 'jacob', repository: rawDetails().data.repository } },
  { data: { repository: { pullRequest: null } } },
  { data: { repository: null } },
  null,
  []
]

const MERGE_METHOD_REPOS: Record<string, unknown>[] = [
  { squashMergeAllowed: true, mergeCommitAllowed: true, rebaseMergeAllowed: true, viewerDefaultMergeMethod: 'REBASE' },
  { squashMergeAllowed: false, mergeCommitAllowed: true, rebaseMergeAllowed: true, viewerDefaultMergeMethod: 'SQUASH' },
  { squashMergeAllowed: 'yes', viewerDefaultMergeMethod: 'OCTOPUS' },
  {},
  { squashMergeAllowed: true, viewerDefaultMergeMethod: 'squash' },
  { rebaseMergeAllowed: true, viewerDefaultMergeMethod: null },
  { mergeCommitAllowed: true, rebaseMergeAllowed: true, viewerDefaultMergeMethod: 'MERGE' }
]

const WHERE_MERGE = { root: '/r', worktree: '/r/w' }
const MERGE_REQUESTS: unknown[] = [
  { ...WHERE_MERGE, method: 'squash', when: 'now', deleteRemoteBranch: false },
  { ...WHERE_MERGE, method: 'octopus', when: 'now', deleteRemoteBranch: false },
  { ...WHERE_MERGE, method: 'rebase', when: 'when-ready', deleteRemoteBranch: true },
  { ...WHERE_MERGE, method: 'merge', when: 'later', deleteRemoteBranch: true },
  { ...WHERE_MERGE, method: 'merge', when: 'now', deleteRemoteBranch: 'no' },
  { ...WHERE_MERGE, method: 'merge', when: 'now' },
  { root: 'r', worktree: '/r/w', method: 'merge', when: 'now', deleteRemoteBranch: true },
  'x'
]
const PR_TARGETS: unknown[] = [WHERE_MERGE, { root: '/r' }, { ...WHERE_MERGE, extra: true }, null, [WHERE_MERGE]]

const blocked = { ...details, required: { total: 1, failing: ['test'], pending: 0 } }
const { details: _gone, ...BARE } = OPEN_PR
const BLOCKER_INPUTS: { pr: PullRequestInfo; method: 'squash' | 'merge' | 'rebase'; remoteAhead: boolean; when?: 'now' | 'when-ready' }[] = [
  { pr: OPEN_PR, method: 'squash', remoteAhead: false },
  { pr: { ...OPEN_PR, state: 'draft' }, method: 'squash', remoteAhead: false },
  { pr: OPEN_PR, method: 'squash', remoteAhead: true },
  { pr: { ...OPEN_PR, details: blocked }, method: 'squash', remoteAhead: false },
  { pr: { ...OPEN_PR, details: blocked }, method: 'squash', remoteAhead: false, when: 'when-ready' },
  { pr: { ...OPEN_PR, details: blocked }, method: 'squash', remoteAhead: false, when: 'now' },
  { pr: OPEN_PR, method: 'rebase', remoteAhead: false },
  { pr: { ...OPEN_PR, details: { ...details, inMergeQueue: true } }, method: 'squash', remoteAhead: false },
  { pr: BARE, method: 'squash', remoteAhead: false },
  { pr: { ...BARE, state: 'merged' }, method: 'squash', remoteAhead: true },
  { pr: { ...OPEN_PR, state: 'closed' }, method: 'merge', remoteAhead: true },
  { pr: { ...OPEN_PR, state: 'merged', details: { ...details, inMergeQueue: true, required: { total: 5, failing: ['a', 'b', 'c', 'd'], pending: 0 } } }, method: 'rebase', remoteAhead: true }
]

const STATUSES_FOR_LIVE: (PrStatus | null)[] = [
  null,
  { worktree: '/w', branch: 'feat', pr: null },
  { worktree: '/w', branch: 'feat', pr: OPEN_PR },
  { worktree: '/w', branch: 'feat', pr: OPEN_PR, local: { head: OID, remoteAhead: false } },
  { worktree: '/w', branch: 'feat', pr: OPEN_PR, local: { head: HEAD, remoteAhead: false } },
  { worktree: '/w', branch: 'feat', pr: OPEN_PR, local: { head: HEAD, remoteAhead: true } },
  { worktree: '/w', branch: 'feat', pr: { ...OPEN_PR, state: 'draft' }, local: { head: HEAD, remoteAhead: false } },
  { worktree: '/w', branch: 'feat', pr: { ...OPEN_PR, state: 'merged' }, local: { head: HEAD, remoteAhead: false } },
  { worktree: '/w', branch: null, pr: BARE, local: { head: HEAD, remoteAhead: false }, error: { message: 'x', since: 1 } }
]

// ── computing ───────────────────────────────────────────────────────────────────────────────────────────────────

const loneSurrogates: string[] = []
/** Outputs as Swift holds them; the sections whose outputs had a lone surrogate are listed in `loneSurrogates`. */
function swift<T>(section: string, value: T): T {
  if (hasLoneSurrogate(value) && !loneSurrogates.includes(section)) loneSurrogates.push(section)
  return swiftStrings(value) as T
}

function compute() {
  const S = (section: string) => <T>(value: T) => swift(section, value)
  return {
    note: 'Outputs that had a lone surrogate (a cut inside a pair) hold U+FFFD, as a Swift String does; see loneSurrogates.',
    constants: {
      PR_JSON_FIELDS: P.PR_JSON_FIELDS,
      PR_POLL: P.PR_POLL,
      MAX_PR_BODY: P.MAX_PR_BODY,
      MAX_COMMIT_MESSAGE: P.MAX_COMMIT_MESSAGE,
      MAX_SHIP_FILES: P.MAX_SHIP_FILES,
      PR_TEMPLATE_PATHS: P.PR_TEMPLATE_PATHS,
      EVIDENCE_START: P.EVIDENCE_START,
      EVIDENCE_END: P.EVIDENCE_END,
      PR_DETAIL_LIMITS: P.PR_DETAIL_LIMITS,
      PR_DETAILS_QUERY: P.PR_DETAILS_QUERY,
      THREAD_REPLY_COMMAND: P.THREAD_REPLY_COMMAND,
      THREAD_RESOLVE_COMMAND: P.THREAD_RESOLVE_COMMAND,
      WAVI_TEXT_MARK: both(() => P.WAVI_TEXT_MARK),
      AUTO_MERGE_OFF: both(() => P.AUTO_MERGE_OFF)
    },
    stripControl: [
      '\u001b[31mred\u001b[0m',
      '\u001b]8;;https://x\u001b\\link\u001b]8;;\u001b\\',
      '\u001b]0;title\u0007after',
      '\u001b]0;unterminated',
      '\u001bMreverse \u001b_apc',
      '\u001b(B charset',
      'tab\tnl\ncr\rdel\u007fc1\u0085\u009f',
      '\u001b[?25h\u001b[2;3H',
      '\u001b',
      'plain 中文 😀',
      ...IW_STRIP
    ]
      .filter((text, i, all) => all.indexOf(text) === i)
      .map((text) => ({ text, out: P.stripControl(text) })),
    summarizeChecks: ROLLUPS.map((rollup) => ({ rollup, ...S('summarizeChecks')(both(() => P.summarizeChecks(rollup))) })),
    checkEntries: [
      ...ROLLUPS.map((rollup) => ({ rollup, limit: 100 })),
      { rollup: TIMED_ROLLUP, limit: 100 },
      { rollup: ROLLUPS[0], limit: 2 },
      { rollup: ROLLUPS[0], limit: 0 }
    ].map(({ rollup, limit }) => ({ rollup, limit, ...S('checkEntries')(both(() => P.checkEntries(rollup, limit))) })),
    pickPullRequest: PICKS.map(({ raw, headOwner = null }) => ({ raw, headOwner, ...S('pickPullRequest')(both(() => P.pickPullRequest(raw, headOwner))) })),
    repoFromRemoteUrl: union(REMOTE_URLS, IW_REMOTES).map((url) => ({ url, out: P.repoFromRemoteUrl(url) })),
    repoArg: [{ repo: { host: 'github.com', owner: 'acme', name: 'widget' }, out: P.repoArg({ host: 'github.com', owner: 'acme', name: 'widget' }) }],
    ghResolvedRemote: union(GH_CONFIG, IW_RESOLVED).map((text) => ({ text, out: P.ghResolvedRemote(text) })),
    nextPollDelay: [
      ...[info('open', 'pending'), info('open', 'failing'), info('open', 'passing'), info('open', 'none'), info('draft', 'pending'), info('merged', 'passing'), info('closed', 'pending'), null].flatMap((pr) =>
        [true, false].map((focused) => ({ pr, focused, failures: 0 }))
      ),
      ...[1, 2, 3, 5, 6, 11, 12, 40].map((failures) => ({ pr: null, focused: true, failures })),
      { pr: info('open', 'pending'), focused: false, failures: 2 }
    ].map((input) => ({ ...input, out: P.nextPollDelay(input) })),
    ghOutputs: union(GH_OUTPUTS, IW_RATE, IW_SIGNED_OUT).map((text) => ({ text, rateLimited: P.isRateLimited(text), signedOut: P.isSignedOut(text) })),
    parsePrTargets: TARGETS.map((raw) => ({ raw, out: P.parsePrTargets(raw) })),
    parsePrTarget: PR_TARGETS.map((raw) => ({ raw, out: P.parsePrTarget(raw) })),
    parsePrCreateRequest: CREATES.map((raw) => {
      const out = P.parsePrCreateRequest(raw)
      return { raw, out: out && { ...out, body: out.body ?? null, draft: out.draft ?? false, pushApproved: out.pushApproved ?? false } }
    }),
    parsePrCloseRequest: CLOSES.map((raw) => ({ raw, out: P.parsePrCloseRequest(raw) })),
    parsePrMergeRequest: MERGE_REQUESTS.map((raw) => ({ raw, out: P.parsePrMergeRequest(raw) })),
    isFullSha: SHAS.map((value) => ({ value, out: P.isFullSha(value) })),
    commitMessage: MESSAGES.map((text) => ({ text, out: P.commitMessage(text), subject: P.commitSubject(text) })),
    parsePrCommitRequest: COMMITS.map((raw) => ({ raw, out: P.parsePrCommitRequest(raw) })),
    parseStatusZ: STATUSES.map((out) => ({ out, files: P.parseStatusZ(out).map((f) => ({ ...f, oldPath: f.oldPath ?? null, untracked: f.untracked ?? false })) })),
    evidenceBlock: EVIDENCE.map((checks) => ({ checks: checks ?? null, out: P.evidenceBlock({ checks }) })),
    withEvidence: BODIES.map(([body, block]) => ({ body, block, out: P.withEvidence(body, block) })),
    prTitle: TITLES.map(([title, branch]) => ({ title, branch, out: S('prTitle')(P.prTitle(title, branch)) })),
    prBody: SUBJECTS.map((subjects) => ({ subjects, ...S('prBody')(both(() => P.prBody(subjects))) })),
    parseCreatedUrl: CREATED.map((stdout) => ({ stdout, out: P.parseCreatedUrl(stdout) })),
    prStateLabel: (['draft', 'open', 'merged', 'closed'] as const).map((state) => ({ state, ...both(() => P.prStateLabel(state)) })),
    checksLabel: ROLLUPS.map((rollup) => {
      const checks = swift('checksLabel', inLang('zh', () => P.summarizeChecks(rollup)))
      return { checks, ...S('checksLabel')(both(() => P.checksLabel(checks))) }
    }),
    prDescription: [
      ...(['draft', 'open', 'merged', 'closed'] as const).flatMap((state) =>
        ROLLUPS.slice(0, 4).map((rollup) => ({ number: 12, state, url: 'https://github.com/a/b/pull/12', checks: inLang('zh', () => P.summarizeChecks(rollup)) }))
      ),
      { number: 123456, state: 'open' as const, url: 'https://github.com/a/b/pull/123456', checks: inLang('zh', () => P.summarizeChecks([])) }
    ].map((pr) => ({ pr, ...both(() => P.prDescription(pr)) })),
    repoMergeMethods: MERGE_METHOD_REPOS.map((repo) => ({ repo, out: P.repoMergeMethods(repo) })),
    parsePrDetails: DETAILS.map((raw) => ({ raw, ...S('parsePrDetails')(both(() => P.parsePrDetails(raw))) })),
    mergeBlockers: BLOCKER_INPUTS.map((input) => ({ ...input, when: input.when ?? null, ...both(() => P.mergeBlockers(input)) })),
    mergeArgs: [
      { repo: { host: 'github.com', owner: 'a', name: 'b' }, number: 7, method: 'squash' as const, headOid: HEAD, auto: true },
      { repo: { host: 'ghe.corp', owner: 'team', name: 'svc' }, number: 1234567, method: 'rebase' as const, headOid: OID, auto: false },
      { repo: { host: 'github.com', owner: 'a', name: 'b' }, number: 1, method: 'merge' as const, headOid: 'b'.repeat(64), auto: false }
    ].map((i) => ({ ...i, out: P.mergeArgs(i.repo, i.number, i.method, i.headOid, i.auto) })),
    threadReplyRules: [null, 'Claude Code', 'Codex', ''].map((agent) => ({ agent, ...both(() => P.threadReplyRules(agent)) })),
    livePr: STATUSES_FOR_LIVE.map((status) => ({ status, live: P.livePr(status), unpushed: P.unpushedOf(status) })),
    loneSurrogates
  }
}

describe('pull-requests vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/pull-requests.json is what the TS computes', () => {
    const value = compute()
    expect(value.loneSurrogates.sort()).toEqual(['checkEntries', 'checksLabel', 'pickPullRequest', 'prBody', 'prTitle', 'summarizeChecks'])
    const now = JSON.stringify(packRuns(withoutRepeatedCases(value)), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
