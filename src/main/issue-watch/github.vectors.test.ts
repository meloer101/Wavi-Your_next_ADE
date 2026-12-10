// Inputs and outputs of the gh-text helpers 自动领取 (PRD F26) calls — src/shared/pull-requests.ts's stripControl,
// isRateLimited, isSignedOut, repoFromRemoteUrl and ghResolvedRemote, src/main/pull-requests.ts's ghLoggedInHosts and
// src/main/git/run.ts's lastLines — for the native app's Swift port to replay (PRD §6.21). Recomputed by this test, so the
// file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/main/issue-watch/github.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/IssueWatchGitHubTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import { ghResolvedRemote, isRateLimited, isSignedOut, repoFromRemoteUrl, stripControl } from '@shared/pull-requests'
import { swiftStrings, withoutRepeatedCases } from '@shared/swift-vectors'
import { lastLines } from '../git/run'

vi.mock('electron', () => ({
  app: { on: () => {}, getPath: () => '/nonexistent' },
  ipcMain: { handle: () => {}, on: () => {} },
  BrowserWindow: { getAllWindows: () => [], getFocusedWindow: () => null, fromWebContents: () => null }
}))

// Imported after the mock: src/main/pull-requests.ts reaches electron.
const { ghLoggedInHosts } = await import('../pull-requests')

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/issue-watch-github.json')

const STRIP = [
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

const RATE = [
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

const SIGNED_OUT = [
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

const LAST: Array<[string, number, number]> = [
  ['one\ntwo\nthree\nfour', 3, 500],
  ['  \n one \n two \n\n', 3, 500],
  ['a\nb\nc', 2, 200],
  ['', 2, 200],
  ['x'.repeat(300), 2, 200],
  ['line1\r\nline2\r\n', 2, 200],
  [`${'中'.repeat(150)}\n${'文'.repeat(150)}`, 2, 200],
  [`${'a'.repeat(199)}😀`, 1, 200],
  ['one\ntwo', 5, 500]
]

const REMOTES = [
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

const RESOLVED = [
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

const STATUS = [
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
  return withoutRepeatedCases({
    note: 'Generated by src/main/issue-watch/github.vectors.test.ts. Lengths are UTF-16 units, as in JavaScript.',
    stripControl: STRIP.map((input) => ({ input, out: stripControl(input) })),
    isRateLimited: RATE.map((input) => ({ input, out: isRateLimited(input) })),
    isSignedOut: SIGNED_OUT.map((input) => ({ input, out: isSignedOut(input) })),
    lastLines: LAST.map(([text, lines, max]) => swiftStrings({ text, lines, max, out: lastLines(text, lines, max) })),
    repoFromRemoteUrl: REMOTES.map((url) => ({ url, out: repoFromRemoteUrl(url) })),
    ghResolvedRemote: RESOLVED.map((output) => ({ output, out: ghResolvedRemote(output) })),
    ghLoggedInHosts: STATUS.map((printed) => ({ printed, out: [...ghLoggedInHosts(printed)].sort() }))
  })
}

describe('issue-watch github vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/issue-watch-github.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
