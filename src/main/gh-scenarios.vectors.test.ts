// gh and git scenarios of pull-requests.ts, github-board.ts, ship.ts and pr-writer.ts (main) for the native app's Swift port to
// replay (PRD §6.21). gh is never real: a `gh` shim first on the login PATH answers from files in the scenario's `gh` folder and
// records every call; no call reaches GitHub or the network. The project's origin is `git@github.com:acme/widget.git`
// (what gh is asked about) with `core.sshCommand` set to a script that runs git's ssh command in a local folder, so
// fetches and pushes go to a bare repository in the scenario folder. Each scenario is a shell script that builds the
// repos and the gh answers in a fresh temp folder with fixed identity and dates, then a list of calls (each with fresh
// module state per scenario): the arguments, a line summary of the result, and every gh and git run of the call, as
// the shims recorded them (working directory, argv, and the variables the modules set). Paths under the temp folder
// are stored as `<root>`, the random part of a base rebase's or a writer run's temp folder as `XXXXXX`. The agents
// pr-writer runs are never real either: `claude` and `codex` in the scenario's `login` folder are an agent shim that records
// its run and answers from files in the scenario's `agent` folder, and that folder alone is the writer's search PATH (Swift:
// `searchPath:`), so a real agent elsewhere on the machine is never found. Recomputed by this test, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/gh-scenarios.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviCoreTests/GhScenarioTests.swift.
import { execFileSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it, vi } from 'vitest'
import type { BoardDetailResult, BoardList, BoardPrStart } from '@shared/github-board'
import type { GitFailure } from '@shared/git-failures'
import type { PrCloseResult, PrCommitResult, PrCreateResult, PrDraft, PrStatus, PrWriteResult, ShipFile } from '@shared/pull-requests'
import type { ShipMainResult, ShipOperationResult, ShipPreflight, ShipPullBaseResult, ShipPullResult, ShipSyncResult, ShipUncommitResult } from '@shared/ship'
import type { WriteResult } from '@shared/ship-writer'

/**
 * The scenario folder of the running scenario (the login PATH and the push question read it); `writer` while a
 * writeShipText call runs, `escaped` every folder or agent binary the writer looked at outside the scenario folder;
 * `writerPath` replaces the writer's search PATH (the guard's own test only).
 */
const state = vi.hoisted(() => ({ root: '', confirm: true, asked: [] as string[], writer: false, escaped: [] as string[], writerPath: '' }))
vi.mock('./workspace-store', () => ({ isProjectRoot: () => true }))
vi.mock('./confirm', () => ({
  confirm: async (options: { message: string; detail: string; confirmLabel: string }) => {
    state.asked.push(`asked ${options.message}|${options.detail}|${options.confirmLabel}`)
    return state.confirm
  }
}))
vi.mock('./agents-installed', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./agents-installed')>()
  return {
    ...actual,
    userLoginPath: async () => `${state.root}/.bin:${state.root}/login:/usr/bin:/bin`,
    executableOnPath: (path: string, name: string) => {
      const found = actual.executableOnPath(path, name)
      const inRoot = (p: string): boolean => p.startsWith(`${state.root}/`)
      if (state.writer) {
        for (const dir of path.split(':')) if (!inRoot(dir)) state.escaped.push(`folder ${dir}`)
        if (found && !inRoot(found)) state.escaped.push(`binary ${found}`)
      }
      return found
    }
  }
})
// The writer's search PATH: the scenario's login folder only (the real one ends in Homebrew's folders).
vi.mock('./git/run', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./git/run')>()
  return { ...actual, searchPath: async () => (state.writer ? state.writerPath || `${state.root}/login` : actual.searchPath()) }
})
// pr-writer's settings (Swift: `settings:`) and quit state (Swift: `isQuitting:`).
vi.mock('./settings', () => ({ getSettings: () => ({ pr: { writerClaudeModel: 'haiku', writerCodexModel: 'gpt-5-mini' } }) }))
vi.mock('./quit', () => ({ isQuitting: () => false }))
vi.mock('electron', () => ({
  app: { on: () => {} },
  ipcMain: { handle: () => {}, on: () => {} },
  BrowserWindow: { getAllWindows: () => [], getFocusedWindow: () => null, fromWebContents: () => null }
}))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/gh-scenarios.json')

/** The environment of the setup scripts and of every call: no user or system git config, fixed identity and dates. */
const ENV: Record<string, string> = {
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_AUTHOR_NAME: 'Wavi Test',
  GIT_AUTHOR_EMAIL: 'test@wavi.invalid',
  GIT_COMMITTER_NAME: 'Wavi Test',
  GIT_COMMITTER_EMAIL: 'test@wavi.invalid',
  GIT_AUTHOR_DATE: '2026-01-01T00:00:00Z',
  GIT_COMMITTER_DATE: '2026-01-01T00:00:00Z'
}

/** The variables the gh shim records: what ghEnv sets. */
const GH_VARS = ['GH_PROMPT_DISABLED', 'GH_NO_UPDATE_NOTIFIER', 'GH_NO_EXTENSION_UPDATE_NOTIFIER', 'GH_SPINNER_DISABLED', 'GH_PAGER', 'NO_COLOR', 'CLICOLOR', 'GIT_TERMINAL_PROMPT', 'LC_ALL', 'LANG', 'LANGUAGE', 'PATH']
/** The variables the git shim records: what the git calls set. */
const GIT_VARS = ['GIT_OPTIONAL_LOCKS', 'GIT_LITERAL_PATHSPECS', 'GIT_SSH_COMMAND', 'GIT_TERMINAL_PROMPT', 'GIT_EDITOR', 'GIT_SEQUENCE_EDITOR', 'LC_ALL', 'PATH']

/** One record per run, appended in a single write: cwd, \x1f + each argument, \x1e + the variables (`~` unset), \x1d. */
const record = (log: string, vars: readonly string[]): string =>
  `rec=$(printf '%s' "$(pwd -P)"; for a in "$@"; do printf '\\037%s' "$a"; done; printf '\\036'; printf '%s|' ${vars.map((v) => `"\${${v}-~}"`).join(' ')})
printf '%s\\035' "$rec" >> "<root>/${log}"
`

const GIT_SHIM = `#!/bin/sh
${record('git.log', GIT_VARS)}exec "<git>" "$@"
`

/** The fake gh: answers from files in <root>/gh. */
const GH_SHIM = `#!/bin/sh
${record('gh.log', GH_VARS)}d="<root>/gh"
case "$1 $2" in
  "auth status")
    if [ -f "$d/signed-out" ]; then echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1; fi
    if [ -f "$d/old-gh" ]; then
      case "$*" in *--active*) echo "unknown flag: --active" >&2; echo "Usage:  gh auth status [flags]" >&2; exit 1 ;; esac
      echo "github.com"; echo "  ✓ Logged in to github.com as t (oauth_token)" >&2
      [ -f "$d/hosts" ] && while read h; do echo "$h" >&2; echo "  ✓ Logged in to $h as t (oauth_token)" >&2; done < "$d/hosts"
      exit 0
    fi
    echo "github.com"; echo "  ✓ Logged in to github.com account t (keyring)"
    [ -f "$d/hosts" ] && while read h; do echo "$h"; echo "  ✓ Logged in to $h account t (keyring)"; done < "$d/hosts"
    exit 0 ;;
  "pr list")
    case "$*" in
      *--head=*)
        if [ -f "$d/rate-limit" ]; then echo "GraphQL: API rate limit exceeded for user ID 1." >&2; exit 1; fi
        if [ -f "$d/list-fail" ]; then cat "$d/list-fail" >&2; exit 1; fi
        cat "$d/pr-list.json" 2>/dev/null || echo '[]'; exit 0 ;;
    esac
    if [ -f "$d/board-rate-limit" ]; then echo "HTTP 403: API rate limit exceeded for user ID 1." >&2; exit 1; fi
    cat "$d/board-pr-list.json" 2>/dev/null || echo '[]'; exit 0 ;;
  "issue list")
    cat "$d/issue-list.json" 2>/dev/null || echo '[]'; exit 0 ;;
  "issue view")
    cat "$d/issue-view.json" 2>/dev/null || { echo "GraphQL: Could not resolve to an issue or pull request with the number of $3. (repository.issue)" >&2; exit 1; }
    exit 0 ;;
  "pr create")
    if [ -f "$d/create-fail" ]; then cat "$d/create-fail" >&2; exit 1; fi
    [ -f "$d/after-create.json" ] && cp "$d/after-create.json" "$d/pr-list.json"
    echo "Creating pull request for feat into main in acme/widget"; echo; echo "https://github.com/acme/widget/pull/7"; exit 0 ;;
  "pr view")
    case " $* " in
      *" --json=headRefName,baseRefName,isCrossRepository "*) cat "$d/pr-head.json"; exit 0 ;;
      *" --json=headRefName,state "*) cat "$d/pr-view.json" 2>/dev/null || echo '{"headRefName":"feat","state":"OPEN"}'; exit 0 ;;
    esac
    cat "$d/pr-detail.json"; exit 0 ;;
  "pr close")
    if [ -f "$d/close-fail" ]; then cat "$d/close-fail" >&2; exit 1; fi
    echo "✓ Closed pull request acme/widget#$3"; exit 0 ;;
  "pr merge")
    if [ -f "$d/merge-fail" ]; then cat "$d/merge-fail" >&2; exit 1; fi
    [ -f "$d/after-merge.json" ] && cp "$d/after-merge.json" "$d/pr-list.json"
    exit 0 ;;
  "api graphql")
    if [ -f "$d/details-fail" ]; then cat "$d/details-fail" >&2; exit 1; fi
    cat "$d/graphql.json" 2>/dev/null || echo '{"data":null}'; exit 0 ;;
  "api user")
    echo "Octo-Cat"; exit 0 ;;
  "api repos/"*)
    if [ -f "$d/api-rate-limit" ]; then echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1; fi
    if [ -f "$d/protected" ]; then echo '{"required_status_checks":null}'; exit 0; fi
    echo '{"message":"Branch not protected","status":"404"}'; echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
esac
echo "unknown command $*" >&2
exit 1
`

/**
 * The fake agent (`claude` / `codex` by its file name): records its run in <root>/agent.log — cwd, \x1f + its name and
 * each argument, \x1e + PATH|TERM_PROGRAM|CLAUDECODE| (~ unset), \x1e + the file after `--output-schema` (~ none),
 * \x1e + its stdin, \x1d — then copies <root>/agent/<name>-o.json to the path after `-o` and prints
 * <root>/agent/<name>.out, when they exist.
 */
const AGENT_SHIM = `#!/bin/sh
d="<root>/agent"; n=\${0##*/}; schema='~'; out=''; prev=''
for a in "$@"; do
  if [ "$prev" = --output-schema ]; then schema=$(/bin/cat "$a"); fi
  if [ "$prev" = -o ]; then out=$a; fi
  prev=$a
done
rec=$(printf '%s' "$(pwd -P)"; printf '\\037%s' "$n"; for a in "$@"; do printf '\\037%s' "$a"; done; printf '\\036%s|%s|%s|' "\${PATH-~}" "\${TERM_PROGRAM-~}" "\${CLAUDECODE-~}"; printf '\\036%s\\036' "$schema"; /bin/cat)
printf '%s\\035' "$rec" >> "<root>/agent.log"
if [ -n "$out" ] && [ -f "$d/$n-o.json" ]; then /bin/cp "$d/$n-o.json" "$out"; fi
if [ -f "$d/$n.out" ]; then /bin/cat "$d/$n.out"; fi
exit 0
`

/**
 * `c <second> <commit args>`: a commit at 2026-01-01T00:00:<second>Z. `prlist <state> <conclusion> [file]`: gh's PR #7
 * list with the local feat as its head. `details <autoMergeAllowed> <inMergeQueue> <required conclusion>`: the PR's
 * GraphQL details with the local feat as its head.
 */
const PRELUDE = `set -e
c() { s=$1; shift; GIT_AUTHOR_DATE="2026-01-01T00:00:\${s}Z" GIT_COMMITTER_DATE="2026-01-01T00:00:\${s}Z" git commit -q "$@"; }
feat() { git -C "$WAVI_ROOT/repo" rev-parse feat; }
prlist() { printf '[{"number":7,"state":"%s","isDraft":false,"url":"https://github.com/acme/widget/pull/7","isCrossRepository":false,"headRepositoryOwner":{"login":"acme"},"headRefOid":"%s","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"%s"}]}]' "$1" "$(feat)" "$2" > "$WAVI_ROOT/gh/\${3:-pr-list.json}"; }
details() { printf '{"data":{"viewer":{"login":"jacob"},"repository":{"autoMergeAllowed":%s,"deleteBranchOnMerge":false,"squashMergeAllowed":true,"mergeCommitAllowed":true,"rebaseMergeAllowed":false,"viewerDefaultMergeMethod":"SQUASH","pullRequest":{"id":"PR_kw7","headRefOid":"%s","reviewDecision":"REVIEW_REQUIRED","mergeStateStatus":"BLOCKED","isInMergeQueue":%s,"autoMergeRequest":null,"commits":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"%s","isRequired":true}]}}}}]},"reviewThreads":{"nodes":[]},"comments":{"nodes":[]},"reviews":{"nodes":[]}}}}}' "$1" "$(feat)" "$2" "$3" > "$WAVI_ROOT/gh/graphql.json"; }
`

/**
 * The hub (a bare acme/widget.git that the ssh script serves), repo on main pushed to it, and a linked worktree wt on
 * feat (base main) two commits ahead, not pushed.
 */
const BASE = `mkdir -p hub/acme home gh login && git init -q --bare -b main hub/acme/widget.git
printf '#!/bin/sh\\nfor a; do last=$a; done\\ncd "%s/hub" && exec sh -c "$last"\\n' "$WAVI_ROOT" > ssh && chmod +x ssh
git init -q -b main repo && cd repo
printf 'a\\n' > a.txt && git add -A && c 10 -m init
git remote add origin git@github.com:acme/widget.git
git config ssh.variant simple && git config core.sshCommand "$WAVI_ROOT/ssh"
git push -q -u origin main 2>/dev/null
git worktree add -q -b feat ../wt && git config branch.feat.base main
cd ../wt && printf 'b\\n' > b.txt && git add -A && c 11 -m 'Make nav sticky'
printf 'c\\n' > c.txt && git add -A && c 12 -m 'Test nav'
cd "$WAVI_ROOT"
`
/** feat pushed, with its upstream. */
const PUSHED = `git -C wt push -q -u origin feat 2>/dev/null
`
/** A second clone of the hub that moves branches there. */
const OTHER = `git clone -q hub/acme/widget.git other
`
/** A project whose only remote is on GitLab, on topic (base main) one commit ahead. */
const LAB = `git init -q -b main lab && cd lab && printf 'x\\n' > x.txt && git add -A && c 10 -m x
git remote add origin https://gitlab.com/acme/lab.git && git switch -q -c topic && printf 'y\\n' > y.txt && git add -A && c 11 -m y
git config branch.topic.base main && cd "$WAVI_ROOT"
`

const BOARD_FILES = `cat > gh/issue-list.json <<'EOF'
[{"number":3,"title":"Safari 白屏","url":"https://github.com/acme/widget/issues/3","author":{"login":"lin"},"labels":[{"name":"bug"}],"comments":[{},{}],"updatedAt":"2026-11-12T08:00:00Z"}]
EOF
cat > gh/board-pr-list.json <<'EOF'
[{"number":7,"title":"导航吸顶","url":"https://github.com/acme/widget/pull/7","author":{"login":"jacob"},"labels":[],"comments":[],"updatedAt":"2026-11-13T08:00:00Z","isDraft":false,"reviewDecision":"REVIEW_REQUIRED","reviewRequests":[{"login":"octo-cat"}],"statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]}]
EOF
cat > gh/issue-view.json <<'EOF'
{"number":3,"title":"Safari 白屏","url":"https://github.com/acme/widget/issues/3","state":"OPEN","author":{"login":"lin"},"createdAt":"2026-11-10T08:00:00Z","labels":[{"name":"bug"}],"assignees":[{"login":"jacob"}],"body":"Steps","comments":[{"author":{"login":"jacob"},"body":"On it","createdAt":"2026-11-11T08:00:00Z"}]}
EOF
cat > gh/pr-detail.json <<'EOF'
{"number":7,"title":"导航吸顶","url":"https://github.com/acme/widget/pull/7","state":"OPEN","author":{"login":"jacob"},"createdAt":"2026-11-10T08:00:00Z","labels":[],"assignees":[],"body":"- Make nav sticky","comments":[],"isDraft":true,"headRefName":"feat","baseRefName":"main","isCrossRepository":false,"additions":3,"deletions":1,"changedFiles":2,"reviewDecision":"APPROVED","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-10T08:00:00Z","completedAt":"2026-11-10T08:05:00Z"}]}
EOF
printf '{"headRefName":"feat","baseRefName":"main","isCrossRepository":false}' > gh/pr-head.json
git -C hub/acme/widget.git update-ref refs/pull/8/head "$(git -C repo rev-parse feat~1)"
`

type Call = { fn: string; args: unknown[]; before?: string; confirm?: boolean }
type Scenario = { name: string; setup: string; calls: Call[] }

const WT = { root: '<root>/repo', worktree: '<root>/wt' }

/** `<git commands in other>` then a push of its main to the hub. */
const otherMain = (file: string, text: string, second: number): string =>
  `cd other && git pull -q --ff-only origin main 2>/dev/null && printf '${text}\\n' > ${file} && git add -A && c ${second} -m 'main ${file}' && git push -q origin main 2>/dev/null && cd "$WAVI_ROOT"`

const MAIN = { root: '<root>/repo', worktree: '<root>/repo' }

/** The agent shim as claude and codex on the login PATH, wt's AGENTS.md, and each agent's answer. */
const WRITER = `cp .agent login/claude && cp .agent login/codex && mkdir agent
printf 'Commit subjects: imperative mood, no trailing period.\\nUse tabs.\\n' > wt/AGENTS.md
printf '{"type":"result","subtype":"success","is_error":false,"result":"","structured_output":{"message":"Make nav sticky\\\\n\\\\nAlso tests it."}}' > agent/claude.out
printf '{"type":"thread.started"}\\n{"type":"turn.completed"}\\n' > agent/codex.out
printf '{"title":"Sticky nav","body":"- Make nav sticky\\\\n- Test nav"}' > agent/codex-o.json
`
/** Claude's answer on one line, and `mib` MiB of filler with no line break. */
const BIG = `printf '\\n{"type":"result","structured_output":{"message":"Big"}}\\n'`
const FILLER = (mib: number): string => `head -c ${mib * 1024 * 1024} /dev/zero | tr '\\000' x`
/** A write request on wt. */
const WRITE = (extra: Record<string, unknown>) => ({ ...WT, agent: 'claude', paths: [] as string[], ...extra })

/**
 * pr-writer.ts: AI 写 (PRD F16 v1.68). The search PATH is <root>/login only (the agent shim runs with no other folder, so
 * it calls /bin/cat and /bin/cp). An agent printing more than the 2 MiB pr-writer keeps: the JSON on its first line is
 * still read, JSON after the first 2 MiB is not, and so with 9 MiB (the Swift run stops the agent past 8 MiB).
 */
const WRITER_SCENARIOS: Scenario[] = [
  {
    name: 'writer',
    setup: `${BASE}${PUSHED}${WRITER}`,
    calls: [
      {
        fn: 'writeShipText',
        args: [WRITE({ kind: 'commit', paths: ['b.txt', 'new.txt', 'bin.dat'] })],
        before: `cd wt && printf 'b2\\n' >> b.txt && printf 'n\\n' > new.txt && printf 'x\\000y' > bin.dat`
      },
      { fn: 'writeShipText', args: [WRITE({ kind: 'pr', agent: 'codex', paths: ['b.txt'], pendingMessage: 'Tidy b\n\nMore.' })] },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit' })] },
      { fn: 'writeShipText', args: [{ ...MAIN, kind: 'pr', agent: 'claude', paths: [] }] },
      { fn: 'writeShipText', args: [{ ...MAIN, kind: 'commit', agent: 'gemini', paths: [] }] },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `printf 'not json' > agent/claude.out` },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `${BIG} > agent/claude.out && ${FILLER(3)} >> agent/claude.out` },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `${FILLER(3)} > agent/claude.out && ${BIG} >> agent/claude.out` },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `${BIG} > agent/claude.out && ${FILLER(9)} >> agent/claude.out` },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `rm login/claude && printf '{"message":"Update b"}' > agent/codex-o.json` },
      { fn: 'writeShipText', args: [WRITE({ kind: 'commit', paths: ['b.txt'] })], before: `rm login/codex` }
    ]
  }
]

/** ship.ts: the merge chain's steps (PRD F16). */
const SHIP_SCENARIOS: Scenario[] = [
  {
    name: 'ship-preflight',
    setup: BASE,
    calls: [
      { fn: 'shipPreflight', args: [WT] },
      { fn: 'shipPreflight', args: [WT], before: 'touch gh/protected' },
      { fn: 'shipPreflight', args: [MAIN] },
      { fn: 'shipPreflight', args: [{ root: '<root>/repo', worktree: '<root>/nope' }] },
      { fn: 'shipPreflight', args: [{ root: 'repo', worktree: 'wt' }] }
    ]
  },
  {
    name: 'ship-protected',
    setup: `${BASE}touch gh/protected
`,
    calls: [{ fn: 'shipPreflight', args: [WT] }]
  },
  {
    name: 'ship-rate-limited',
    setup: `${BASE}touch gh/api-rate-limit
`,
    calls: [
      { fn: 'shipPreflight', args: [WT] },
      { fn: 'shipPreflight', args: [WT] }
    ]
  },
  {
    name: 'ship-signed-out',
    setup: `${BASE}touch gh/signed-out
`,
    calls: [
      { fn: 'shipPreflight', args: [WT] },
      { fn: 'shipToMain', args: [{ ...WT, message: '', method: 'merge', push: true, head: '@feat' }] }
    ]
  },
  {
    name: 'ship-main',
    setup: `${BASE}${PUSHED}`,
    calls: [
      { fn: 'shipToMain', args: [{ ...WT, message: '', method: 'merge', head: '@feat' }] },
      { fn: 'shipPreflight', args: [WT] },
      { fn: 'pushBaseAgain', args: [WT] },
      { fn: 'pushBaseAgain', args: [WT] },
      { fn: 'shipPreflight', args: [MAIN] }
    ]
  },
  {
    name: 'ship-main-push',
    setup: BASE,
    calls: [{ fn: 'shipToMain', args: [{ ...WT, message: '', title: ' 导航\t吸顶 ', closes: 3, method: 'squash', push: true, head: '@feat' }] }]
  },
  {
    name: 'ship-main-refused',
    setup: BASE,
    calls: [
      { fn: 'shipToMain', args: [{ ...WT, message: 1, method: 'merge' }] },
      { fn: 'shipToMain', args: [{ ...WT, message: '', method: 'merge', head: '@main' }] },
      { fn: 'shipToMain', args: [{ ...WT, message: 'Rebase it', method: 'rebase' }], before: `printf 'B2\\n' > wt/b.txt` },
      {
        fn: 'shipToMain',
        args: [{ ...WT, message: '', method: 'merge' }],
        before: `git -C wt checkout -q -- b.txt && cd repo && printf 'X\\n' > b.txt && git add -A && c 20 -m 'main b'`
      },
      {
        fn: 'shipToMain',
        args: [{ root: '<root>/repo', worktree: '<root>/fresh', message: '', method: 'squash' }],
        before: 'git -C repo worktree add -q -b fresh ../fresh && git -C repo config branch.fresh.base main'
      },
      { fn: 'shipToMain', args: [{ ...MAIN, message: '', method: 'merge' }] }
    ]
  },
  {
    name: 'ship-push-behind',
    setup: `${BASE}${OTHER}`,
    calls: [
      { fn: 'shipToMain', args: [{ ...WT, message: 'Nav\n\nSticky', method: 'squash', head: '@feat' }] },
      { fn: 'pushBaseAgain', args: [WT], before: otherMain('m.txt', 'm', 20) },
      { fn: 'pullBaseWorktree', args: [WT] },
      { fn: 'pushBaseAgain', args: [WT] },
      {
        fn: 'pushBaseAgain',
        args: [MAIN],
        before: `printf '#!/bin/sh\\necho "error: GH006: Protected branch update failed for refs/heads/main." >&2\\nexit 1\\n' > hub/acme/widget.git/hooks/pre-receive && chmod +x hub/acme/widget.git/hooks/pre-receive
cd repo && printf 'p\\n' > p.txt && git add -A && c 40 -m p`
      }
    ]
  },
  {
    name: 'ship-sync-rebase',
    setup: `${BASE}${OTHER}${otherMain('m.txt', 'm', 20)}
`,
    calls: [
      { fn: 'syncWorktree', args: [WT] },
      { fn: 'syncWorktree', args: [WT] },
      { fn: 'syncWorktree', args: [WT], before: `${otherMain('n.txt', 'n', 21)} && printf 'dirty\\n' >> wt/c.txt` },
      { fn: 'syncWorktree', args: [WT], before: `git -C wt checkout -q -- c.txt && ${otherMain('b.txt', 'Z', 22)}` },
      { fn: 'syncWorktree', args: [WT], before: 'mv hub hub-gone' }
    ]
  },
  {
    name: 'ship-sync-merge',
    setup: `${BASE}${PUSHED}${OTHER}${otherMain('m.txt', 'm', 20)}
`,
    calls: [
      { fn: 'syncWorktree', args: [WT] },
      { fn: 'shipPreflight', args: [WT] }
    ]
  },
  {
    name: 'ship-pull',
    setup: `${BASE}${PUSHED}${OTHER}`,
    calls: [
      {
        fn: 'pullWorktree',
        args: [WT],
        before: `cd other && git fetch -q origin && git checkout -q -b feat origin/feat && printf 'o\\n' > o.txt && git add -A && c 30 -m other && git push -q origin feat 2>/dev/null`
      },
      { fn: 'pullWorktree', args: [WT] },
      {
        fn: 'pullWorktree',
        args: [WT],
        before: `cd other && printf 'o2\\n' > o2.txt && git add -A && c 31 -m other2 && git push -q origin feat 2>/dev/null
cd ../wt && printf 'l\\n' > l.txt && git add -A && c 32 -m local`
      },
      { fn: 'pullWorktree', args: [WT], before: 'git -C other push -q origin --delete feat 2>/dev/null' },
      {
        fn: 'pullWorktree',
        args: [{ root: '<root>/repo', worktree: '<root>/fresh' }],
        before: 'git -C repo worktree add -q -b fresh ../fresh && git -C repo config branch.fresh.base main'
      }
    ]
  },
  {
    name: 'ship-pull-base',
    setup: `${BASE}${OTHER}`,
    calls: [
      { fn: 'pullBaseWorktree', args: [WT], before: otherMain('m.txt', 'm', 20) },
      { fn: 'pullBaseWorktree', args: [WT] },
      {
        fn: 'pullBaseWorktree',
        args: [WT],
        before: `cd repo && printf 'r\\n' > r.txt && git add -A && c 21 -m r && printf 'A\\n' > a.txt && cd "$WAVI_ROOT" && ${otherMain('m2.txt', 'm2', 22)}`
      },
      { fn: 'pullBaseWorktree', args: [WT], before: 'git -C repo checkout -q -- a.txt' },
      {
        fn: 'pullBaseWorktree',
        args: [WT],
        before: `cd repo && printf 's\\n' > s.txt && git add -A && c 23 -m s && git switch -q -c side && cd "$WAVI_ROOT" && ${otherMain('m3.txt', 'm3', 24)}`
      },
      {
        fn: 'pullBaseWorktree',
        args: [WT],
        before: `cd repo && git switch -q main && printf 'L\\n' > k.txt && git add -A && c 25 -m k && git switch -q side && cd "$WAVI_ROOT" && ${otherMain('k.txt', 'R', 26)}`
      },
      { fn: 'pullBaseWorktree', args: [WT], before: 'git -C repo switch -q main' },
      { fn: 'shipPreflight', args: [MAIN] },
      { fn: 'shipOperation', args: [{ ...MAIN, action: 'abort' }], before: `printf 'mine\\n' > repo/k.txt` },
      { fn: 'shipOperation', args: [{ ...MAIN, action: 'abort', force: true, confirmed: ['k.txt'] }] }
    ]
  },
  {
    name: 'ship-operation',
    setup: `${BASE}cd repo && printf 'M\\n' > b.txt && git add -A && c 20 -m 'main b' && cd ../wt && (git merge -q main >/dev/null 2>&1 || true) && cd "$WAVI_ROOT"
`,
    calls: [
      { fn: 'shipPreflight', args: [WT] },
      { fn: 'syncWorktree', args: [WT] },
      { fn: 'shipOperation', args: [{ ...WT, action: 'continue' }] },
      { fn: 'shipOperation', args: [{ ...WT, action: 'abort' }], before: `printf 'resolved\\n' > wt/b.txt` },
      { fn: 'shipOperation', args: [{ ...WT, action: 'abort', force: true, confirmed: ['b.txt'] }] },
      { fn: 'shipOperation', args: [{ ...WT, action: 'continue' }] },
      {
        fn: 'shipOperation',
        args: [{ ...WT, action: 'continue' }],
        before: `cd wt && (git merge -q main >/dev/null 2>&1 || true) && printf 'resolved\\n' > b.txt && git add b.txt`
      },
      { fn: 'uncommit', args: [{ ...WT, commit: '@feat' }] },
      { fn: 'uncommit', args: [{ ...WT, commit: '@main' }] },
      { fn: 'uncommit', args: [{ ...MAIN, commit: '@main' }], before: `cd repo && printf 'u\\n' > u.txt && git add -A && c 30 -m u` },
      { fn: 'uncommit', args: [{ ...MAIN, commit: '@main' }], before: 'git -C repo push -q origin main 2>/dev/null' }
    ]
  }
]

const SCENARIOS: Scenario[] = [
  {
    name: 'gh',
    setup: BASE,
    calls: [
      { fn: 'detectGh', args: [true] },
      { fn: 'detectGh', args: [true], before: `touch gh/old-gh && printf 'GHE.Corp\\n' > gh/hosts` },
      { fn: 'gitHubRepoFromUrl', args: ['git@ghe.corp:team/svc.git'] },
      { fn: 'gitHubRepoFromUrl', args: [' https://gitlab.com/a/b.git\n'] },
      { fn: 'gitHubRepoFromUrl', args: ['https://github.com/acme/widget'] },
      { fn: 'detectGh', args: [true], before: 'rm gh/old-gh gh/hosts && touch gh/signed-out' },
      { fn: 'detectGh', args: [false] }
    ]
  },
  {
    name: 'poll',
    setup: `${BASE}${PUSHED}prlist OPEN SUCCESS && details false false SUCCESS
`,
    calls: [
      { fn: 'branchInfo', args: [WT] },
      { fn: 'poll', args: [[WT, { root: '<root>/repo', worktree: '<root>/repo' }, { root: '<root>/repo', worktree: '<root>/nope' }]] },
      { fn: 'check', args: ['<root>/wt'], before: `cd wt && printf 'd\\n' > d.txt && git add -A && c 13 -m local` },
      { fn: 'check', args: ['<root>/wt'], before: `rm gh/graphql.json && printf 'HTTP 502: Bad Gateway\\n' > gh/details-fail` },
      { fn: 'openPrNumber', args: ['<root>/wt'] },
      { fn: 'openPrNumber', args: ['<root>/repo'] },
      { fn: 'statuses', args: [] }
    ]
  },
  {
    name: 'poll-errors',
    setup: `${BASE}${PUSHED}printf 'error connecting to api.github.com\\n' > gh/list-fail
`,
    calls: [
      { fn: 'poll', args: [[WT]] },
      { fn: 'check', args: ['<root>/wt'], before: `rm gh/list-fail && prlist OPEN PENDING && printf 'HTTP 404: Not Found\\n' > gh/details-fail` },
      { fn: 'check', args: ['<root>/wt'], before: `rm gh/details-fail && printf '{"data":{"repository":{"pullRequest":null}}}' > gh/graphql.json` },
      { fn: 'check', args: ['<root>/wt'], before: 'touch gh/rate-limit' },
      { fn: 'check', args: ['<root>/wt'] }
    ]
  },
  {
    name: 'merged-on-github',
    setup: `${BASE}${PUSHED}${OTHER}prlist OPEN SUCCESS && details false false SUCCESS
cd other && printf 'm\\n' > m.txt && git add -A && c 20 -m 'main moves' && git push -q origin main 2>/dev/null && cd "$WAVI_ROOT"
`,
    calls: [
      { fn: 'poll', args: [[WT]] },
      { fn: 'check', args: ['<root>/wt'], before: 'prlist MERGED SUCCESS' },
      { fn: 'catchUpBase', args: ['<root>/repo', 'origin', 'main', true] }
    ]
  },
  {
    name: 'create',
    setup: BASE,
    calls: [
      { fn: 'prDraft', args: [WT] },
      { fn: 'createPullRequest', args: [{ ...WT, title: ' 导航\t吸顶 ', draft: false }], confirm: false },
      {
        fn: 'prDraft',
        args: [WT],
        before: `mkdir -p wt/.github && printf '## Summary\\n\\n- \\n' > wt/.github/PULL_REQUEST_TEMPLATE.md && cd wt && git add -A && c 13 -m 'Add template'`
      },
      { fn: 'createPullRequest', args: [{ ...WT, title: '导航吸顶', body: 'Body\n\n<details>evidence</details>', draft: true }], before: 'prlist OPEN PENDING after-create.json' },
      { fn: 'createPullRequest', args: [{ ...WT, title: '导航吸顶', draft: false, pushApproved: true }] },
      { fn: 'closePullRequest', args: [{ ...WT, number: 7, branch: 'feat', head: '@feat', deleteRemoteBranch: true }] }
    ]
  },
  {
    name: 'create-refused',
    setup: `${BASE}${LAB}git -C repo worktree add -q -b same ../same && git -C repo config branch.same.base main
`,
    calls: [
      { fn: 'createPullRequest', args: [{ root: '<root>/repo', worktree: '<root>/same', title: 't', draft: false }] },
      { fn: 'createPullRequest', args: [{ root: '<root>/lab', worktree: '<root>/lab', title: 't', draft: false }] },
      { fn: 'createPullRequest', args: [{ root: '<root>/repo', worktree: '<root>/repo', title: 't', draft: false }] },
      { fn: 'createPullRequest', args: [{ root: '<root>/repo', worktree: '<root>/elsewhere', title: 't', draft: false }] },
      {
        fn: 'createPullRequest',
        args: [{ ...WT, title: 't', draft: false, pushApproved: true }],
        before: `printf 'pull request create failed: GraphQL: No commits between main and feat (createPullRequest)\\n' > gh/create-fail`
      },
      { fn: 'closePullRequest', args: [{ ...WT, number: 7, branch: 'feat', head: '@feat', deleteRemoteBranch: true }], before: `printf '{"headRefName":"feat","state":"MERGED"}' > gh/pr-view.json` },
      { fn: 'closePullRequest', args: [{ ...WT, number: 8, branch: 'feat', head: '@feat', deleteRemoteBranch: false }], before: `printf '{"headRefName":"other","state":"OPEN"}' > gh/pr-view.json` },
      { fn: 'closePullRequest', args: [{ ...WT, number: 7, branch: 'feat', head: '@feat', deleteRemoteBranch: false }], before: `rm gh/pr-view.json && printf 'HTTP 404: Not Found\\n' > gh/close-fail` }
    ]
  },
  {
    name: 'commit',
    setup: `${BASE}cd wt && printf 'B\\n' > b.txt && git mv c.txt e.txt && printf 'new\\n' > '中文 名.txt' && printf 'd\\n' > d.txt && cd "$WAVI_ROOT"
`,
    calls: [
      { fn: 'uncommittedFiles', args: ['<root>/wt'] },
      { fn: 'commitWorktree', args: [{ ...WT, message: 'Fix nav\n\nWhy: sticky', paths: ['b.txt', 'e.txt', '中文 名.txt', 'gone.txt'] }] },
      { fn: 'commitWorktree', args: [{ ...WT, message: 'x', paths: ['gone.txt'] }] },
      {
        fn: 'commitWorktree',
        args: [{ ...WT, message: 'Add d', paths: ['d.txt'] }],
        before: `printf '#!/bin/sh\\necho "lint: 2 problems" >&2\\necho "  d.txt:1 no-unused" >&2\\nexit 1\\n' > repo/.git/hooks/pre-commit && chmod +x repo/.git/hooks/pre-commit`
      },
      {
        fn: 'commitWorktree',
        args: [{ root: '<root>/repo', worktree: '<root>/repo', message: 'On main', paths: ['z.txt'] }],
        before: `rm repo/.git/hooks/pre-commit && printf 'z\\n' > repo/z.txt`
      },
      { fn: 'uncommittedFiles', args: ['<root>/wt'] }
    ]
  },
  {
    name: 'push',
    setup: `${BASE}${PUSHED}${OTHER}`,
    calls: [
      { fn: 'pushBranch', args: [WT] },
      { fn: 'pushBranch', args: [WT], before: `cd wt && printf 'd\\n' > d.txt && git add -A && c 13 -m local` },
      {
        fn: 'pushBranch',
        args: [WT],
        before: `cd other && git fetch -q origin && git checkout -q -b feat origin/feat && printf 'o\\n' > o.txt && git add -A && c 30 -m other && git push -q origin feat 2>/dev/null
cd ../wt && printf 'l\\n' > l.txt && git add -A && c 31 -m local2`
      },
      { fn: 'pushBranch', args: [WT] },
      {
        fn: 'pushBranch',
        args: [{ root: '<root>/repo', worktree: '<root>/fresh' }],
        before: `git -C repo worktree add -q -b fresh ../fresh && git -C repo config branch.fresh.base main && cd fresh && printf 'f\\n' > f.txt && git add -A && c 32 -m fresh`
      },
      { fn: 'pushBranch', args: [{ root: '<root>/repo', worktree: '<root>/repo' }] },
      { fn: 'catchUpBase', args: ['<root>/repo', 'origin', 'main', false] }
    ]
  },
  {
    name: 'merge',
    setup: `${BASE}${PUSHED}prlist OPEN SUCCESS && details false false SUCCESS && prlist MERGED SUCCESS after-merge.json
`,
    calls: [
      { fn: 'poll', args: [[WT]] },
      { fn: 'mergePullRequest', args: [{ ...WT, method: 'rebase', when: 'now', deleteRemoteBranch: false }] },
      { fn: 'mergePullRequest', args: [{ ...WT, method: 'squash', when: 'when-ready', deleteRemoteBranch: false }] },
      {
        fn: 'mergePullRequest',
        args: [{ ...WT, method: 'squash', when: 'now', deleteRemoteBranch: false }],
        before: `printf 'GraphQL: Pull Request is not mergeable (mergePullRequest)\\n' > gh/merge-fail`
      },
      { fn: 'mergePullRequest', args: [{ ...WT, method: 'squash', when: 'now', deleteRemoteBranch: true }], before: 'rm gh/merge-fail' },
      { fn: 'mergePullRequest', args: [{ root: '<root>/repo', worktree: '<root>/nope', method: 'squash', when: 'now', deleteRemoteBranch: false }] }
    ]
  },
  {
    name: 'merge-auto',
    setup: `${BASE}${PUSHED}prlist OPEN SUCCESS && details true false SUCCESS
`,
    calls: [
      { fn: 'poll', args: [[WT]] },
      { fn: 'mergePullRequest', args: [{ ...WT, method: 'merge', when: 'now', deleteRemoteBranch: false }], before: `cd wt && printf 'd\\n' > d.txt && git add -A && c 13 -m local` },
      { fn: 'mergePullRequest', args: [{ ...WT, method: 'squash', when: 'when-ready', deleteRemoteBranch: false }], before: 'prlist OPEN SUCCESS && details true true SUCCESS' }
    ]
  },
  {
    name: 'board',
    setup: `${BASE}${PUSHED}${BOARD_FILES}`,
    calls: [
      { fn: 'projectRepo', args: ['<root>/repo'] },
      { fn: 'listBoard', args: [{ root: '<root>/repo', scope: 'all', force: false }] },
      { fn: 'listBoard', args: [{ root: '<root>/repo', scope: 'all', force: false }] },
      { fn: 'listBoard', args: [{ root: '<root>/repo', scope: 'review', force: false }] },
      { fn: 'boardDetail', args: [{ root: '<root>/repo', kind: 'issue', number: 3 }] },
      { fn: 'boardDetail', args: [{ root: '<root>/repo', kind: 'pr', number: 7 }] },
      { fn: 'boardDetail', args: [{ root: '<root>/repo', kind: 'issue', number: 4 }], before: 'rm gh/issue-view.json' },
      { fn: 'prStart', args: [{ root: '<root>/repo', kind: 'pr', number: 7 }] },
      { fn: 'prStart', args: [{ root: '<root>/repo', kind: 'pr', number: 8 }], before: `printf '{"headRefName":"feat/x","baseRefName":"main","isCrossRepository":true}' > gh/pr-head.json` },
      { fn: 'prStart', args: [{ root: '<root>/repo', kind: 'pr', number: 9 }] },
      { fn: 'prStart', args: [{ root: '<root>/repo', kind: 'issue', number: 3 }] },
      { fn: 'listBoard', args: [{ root: '<root>/repo', scope: 'mine', force: true }], before: 'touch gh/board-rate-limit' },
      { fn: 'boardDetail', args: [{ root: '<root>/repo', kind: 'issue', number: 3 }] }
    ]
  },
  {
    name: 'board-signed-out',
    setup: `${BASE}touch gh/signed-out
`,
    calls: [
      { fn: 'listBoard', args: [{ root: '<root>/repo', scope: 'all', force: false }] },
      { fn: 'boardDetail', args: [{ root: '<root>/repo', kind: 'issue', number: 3 }] },
      { fn: 'prStart', args: [{ root: '<root>/repo', kind: 'pr', number: 7 }] }
    ]
  },
  ...SHIP_SCENARIOS,
  ...WRITER_SCENARIOS,
  {
    name: 'board-not-github',
    setup: `${BASE}${LAB}`,
    calls: [
      { fn: 'listBoard', args: [{ root: '<root>/lab', scope: 'all', force: false }] },
      { fn: 'boardDetail', args: [{ root: '<root>/lab', kind: 'issue', number: 3 }] },
      { fn: 'prStart', args: [{ root: '<root>/lab', kind: 'pr', number: 3 }] },
      { fn: 'listBoard', args: [{ root: '<root>/lab', scope: 'bogus', force: false }] }
    ]
  }
]

// ── summaries ───────────────────────────────────────────────────────────────────────────────────────────────────

const v = (x: unknown): string => (x === null || x === undefined ? '-' : String(x))

const failure = (f: GitFailure | undefined): string[] => (f ? [`failure ${f.kind} ${f.message}`] : [])

function status(s: PrStatus | null): string[] {
  if (!s) return ['status -']
  const pr = s.pr
  const d = pr?.details
  return [
    `status ${s.worktree} branch=${v(s.branch)}`,
    ...(pr
      ? [
          `pr #${pr.number} ${pr.state} ${pr.url} checks=${pr.checks.state} ${pr.checks.passed}/${pr.checks.total} pending=${pr.checks.pending} failing=${pr.checks.failing.map((f) => f.name).join(',')} head=${v(pr.headOid)}`
        ]
      : []),
    ...(d
      ? [
          `details ${d.headOid} review=${v(d.reviewDecision)} state=${d.mergeState} queue=${d.inMergeQueue} auto=${v(d.autoMerge)} required=${d.required.total}/${d.required.failing.join(',')}/${d.required.pending} threads=${d.threads} methods=${d.repo.methods.join(',')} default=${d.repo.defaultMethod} autoAllowed=${d.repo.autoMergeAllowed} deleteOnMerge=${d.repo.deleteBranchOnMerge} viewer=${d.viewer}`
        ]
      : []),
    ...(s.local ? [`local ${s.local.head} remoteAhead=${s.local.remoteAhead}`] : []),
    ...(s.error ? [`error ${s.error.message}`] : [])
  ]
}

const files = (list: ShipFile[]): string[] => list.map((f) => `file ${f.status} ${f.path}${f.oldPath ? ` <- ${f.oldPath}` : ''}${f.untracked ? ' untracked' : ''}`)

/** The result of a call as lines, the same on the Swift side (GhScenarioTests.swift). */
function summary(fn: string, result: unknown): string[] {
  switch (fn) {
    case 'detectGh': {
      const r = result as { state: string; hosts: string[] }
      return [`${r.state} hosts=${r.hosts.join(',')}`]
    }
    case 'gitHubRepoFromUrl':
    case 'projectRepo': {
      const r = result as { host: string; owner: string; name: string; remote?: string } | null
      return [r ? `${r.host}/${r.owner}/${r.name}${r.remote ? ` ${r.remote}` : ''}` : 'null']
    }
    case 'branchInfo': {
      const r = result as { cwd: string; branch: string | null; base: string | null; remote: string | null; remoteRef: string | null } | null
      return [r ? `${r.cwd} branch=${v(r.branch)} base=${v(r.base)} remote=${v(r.remote)} remoteRef=${v(r.remoteRef)}` : 'null']
    }
    case 'poll':
    case 'statuses':
      return (result as (PrStatus | null)[]).flatMap(status)
    case 'check':
      return status(result as PrStatus | null)
    case 'openPrNumber':
      return [v(result)]
    case 'createPullRequest': {
      const r = result as PrCreateResult
      return r.ok
        ? [`created ${r.url} #${v(r.number)} existed=${r.existed} pushed=${r.pushed} branch=${r.branch} head=${r.head}`]
        : [`failed ${r.message}`, ...failure(r.failure)]
    }
    case 'closePullRequest': {
      const r = result as PrCloseResult
      return r.ok ? [`closed deleted=${r.branchDeleted} error=${v(r.branchError)}`] : [`failed ${r.message}`]
    }
    case 'prDraft': {
      const r = result as PrDraft
      return r.ok ? [`body ${r.body}`] : [`refused ${r.message}`]
    }
    case 'commitWorktree': {
      const r = result as PrCommitResult
      return r.ok
        ? [`committed ${r.sha} ${r.subject}`]
        : [`refused ${r.reason} ${r.message}`, ...(r.output !== undefined ? [`output ${r.output}`] : []), ...failure(r.failure)]
    }
    case 'pushBranch':
    case 'mergePullRequest': {
      const r = result as PrWriteResult
      return r.ok
        ? [`done ${r.outcome} ${r.message} notCaughtUp=${v(r.baseNotCaughtUp)}`]
        : [`refused ${r.reason} ${r.message} behind=${v(r.behind)}`, ...failure(r.failure)]
    }
    case 'catchUpBase': {
      const r = result as { ok: boolean; message?: string }
      return [r.ok ? 'ok' : `failed ${r.message}`]
    }
    case 'uncommittedFiles':
      return files(result as ShipFile[])
    case 'listBoard': {
      const r = result as BoardList
      if (r.gh !== 'ready') return [`gh ${r.gh}`]
      const p = r.project
      if (p.state !== 'ok') return [p.state === 'error' ? `error ${p.message}` : p.state]
      return [
        `ok ${p.repo.host}/${p.repo.owner}/${p.repo.name}`,
        ...p.issues.map((i) => `issue #${i.number} ${i.title} ${i.url} ${i.author} labels=${i.labels.join(',')} comments=${i.comments} updated=${i.updatedAt}`),
        ...p.prs.map(
          (i) =>
            `pr #${i.number} ${i.title} ${i.url} ${i.author} labels=${i.labels.join(',')} comments=${i.comments} updated=${i.updatedAt} draft=${i.draft} review=${v(i.review)} mine=${i.reviewRequestedFromMe} checks=${i.checks.state} ${i.checks.passed}/${i.checks.total}`
        )
      ]
    }
    case 'boardDetail': {
      const r = result as BoardDetailResult
      if (!r.ok) return [`failed ${r.message}`]
      const d = r.detail
      return [
        `ok ${d.kind} ${d.repo.owner}/${d.repo.name} #${d.number} ${d.title} ${d.url} ${d.state} ${d.author} created=${d.createdAt} labels=${d.labels.join(',')} assignees=${d.assignees.join(',')} commentCount=${d.commentCount}`,
        `body ${d.body}`,
        ...d.comments.map((c) => `comment ${c.author} ${c.createdAt} ${c.body}`),
        ...(d.pr
          ? [
              `pr draft=${d.pr.draft} ${d.pr.headRef} -> ${d.pr.baseRef} cross=${d.pr.crossRepo} +${d.pr.additions} -${d.pr.deletions} files=${d.pr.changedFiles} review=${v(d.pr.review)}`,
              ...d.pr.checks.map((c) => `check ${c.name} ${c.verdict} ${v(c.startedAt)} ${v(c.completedAt)}`)
            ]
          : [])
      ]
    }
    case 'prStart': {
      const r = result as BoardPrStart
      return r.ok ? [`ok ${r.startAt} base=${r.baseRef} head=${v(r.headRef)}`] : [`failed ${r.message}`]
    }
    case 'shipPreflight': {
      const r = result as ShipPreflight
      const op = r.operation ? [`operation ${r.operation.kind} unresolved=${r.operation.unresolved.join(',')}`] : []
      if (!r.ok) return [`failed ${r.message}`, ...op]
      return [
        `ready ${r.branch} base=${r.base} remote=${v(r.remote)} protected=${v(r.baseProtected)} suggested=${r.suggested} uncommitted=${r.uncommitted} ahead=${r.ahead} merged=${r.merged} baseBehind=${r.baseBehindUpstream} baseUnpushed=${v(r.baseUnpushed)} openPr=${v(r.openPr)} head=${r.head} gh=${r.gh}`,
        `onGitHub=${v(r.remoteOnGitHub)} behindBase=${r.behindBase} baseConflicts=${r.baseConflicts ? r.baseConflicts.join(',') : '-'} pushed=${r.pushed} upstream=${r.upstream ? `${r.upstream.ahead}/${r.upstream.behind}` : '-'} baseRemote=${v(r.baseRemote)} pullFrom=${v(r.pullFrom)}`,
        ...op
      ]
    }
    case 'shipToMain':
    case 'pushBaseAgain': {
      const r = result as ShipMainResult
      return r.ok
        ? [`done ${r.commit} pushed=${r.pushed} refused=${r.pushRefused === true} behind=${v(r.behind)} error=${v(r.pushError)}`, ...failure(r.failure)]
        : [`refused ${r.reason} ${r.message} conflicts=${r.conflicts ? r.conflicts.join(',') : '-'} stale=${r.stale === true}`, ...failure(r.failure)]
    }
    case 'syncWorktree': {
      const r = result as ShipSyncResult
      if (r.ok) return [`synced ${r.onto} ${r.ontoRef} notCaughtUp=${v(r.baseNotCaughtUp)}`]
      if (r.reason === 'blocked') return [`blocked ${r.message}`]
      if (r.reason === 'failed') return ['failed', ...failure(r.failure)]
      return [
        `conflicts ${r.mode} files=${r.files.join(',')} conflicts=${r.conflicts.map((c) => `${c.type}:${c.path}`).join(',')} ${r.onto} ${r.ontoRef} notCaughtUp=${v(r.baseNotCaughtUp)}`
      ]
    }
    case 'pullWorktree': {
      const r = result as ShipPullResult
      if (r.ok) return ['pulled']
      return r.reason === 'blocked' ? [`blocked ${r.message}`] : ['failed', ...failure(r.failure)]
    }
    case 'pullBaseWorktree': {
      const r = result as ShipPullBaseResult
      if (r.ok) return [`pulled ${r.pulled ? `${r.pulled.from} ${r.pulled.commits}` : '-'}`]
      if (r.reason === 'blocked') return [`blocked ${r.message}`]
      if (r.reason === 'conflicts') return [`conflicts ${r.files.join(',')}`]
      return ['failed', ...failure(r.failure)]
    }
    case 'uncommit': {
      const r = result as ShipUncommitResult
      return r.ok ? ['done'] : [`refused ${r.message}`]
    }
    case 'shipOperation': {
      const r = result as ShipOperationResult
      if (r.ok) return ['done']
      switch (r.reason) {
        case 'blocked':
          return [`blocked ${r.message}`]
        case 'confirm':
          return [`confirm ${r.files.join(',')}`]
        case 'conflicts':
          return [`conflicts ${r.files.join(',')}`]
        case 'failed':
          return ['failed', ...failure(r.failure)]
      }
      throw new Error('unknown shipOperation result')
    }
    case 'writeShipText': {
      const r = result as WriteResult
      return [!r.ok ? 'failed' : r.kind === 'commit' ? `ok commit ${r.message}` : `ok pr ${r.title}|${r.body}`]
    }
    default:
      throw new Error(`no summary for ${fn}`)
  }
}

// ── running ─────────────────────────────────────────────────────────────────────────────────────────────────────

type PR = typeof import('./pull-requests')
type Board = typeof import('./github-board')
type Ship = typeof import('./ship')
type Writer = typeof import('./pr-writer')

async function call(pr: PR, board: Board, ship: Ship, writer: Writer, watcher: { send: (c: string, p: unknown) => void; isDestroyed: () => boolean }, fn: string, args: unknown[]): Promise<unknown> {
  const str = (i: number): string => args[i] as string
  switch (fn) {
    case 'detectGh': {
      const got = await pr.detectGh(args[0] as boolean)
      // The hosts gh listed: a host is GitHub when gitHubRepoFromUrl says so (it asks no gh while the list is fresh).
      const hosts = ['github.com', 'ghe.corp']
      const known = []
      for (const host of hosts) if (await pr.gitHubRepoFromUrl(`https://${host}/o/n`)) known.push(host)
      return { state: got, hosts: known }
    }
    case 'gitHubRepoFromUrl': return pr.gitHubRepoFromUrl(str(0))
    case 'branchInfo': return pr.branchInfo(args[0] as { root: string; worktree: string })
    case 'poll': {
      const targets = args[0] as { root: string; worktree: string }[]
      pr.watchTargets(watcher, targets)
      return Promise.all(targets.map((t) => pr.checkWorktree(t.worktree)))
    }
    case 'check': return pr.checkWorktree(str(0))
    case 'statuses': return pr.statusesFor(watcher)
    case 'openPrNumber': return pr.openPrNumber(str(0))
    case 'createPullRequest': return pr.createPullRequest(args[0])
    case 'closePullRequest': return pr.closePullRequest(args[0])
    case 'prDraft': return pr.prDraft(args[0])
    case 'commitWorktree': return pr.commitWorktree(args[0])
    case 'pushBranch': return pr.pushBranch(args[0])
    case 'mergePullRequest': return pr.mergePullRequest(args[0])
    case 'catchUpBase': return pr.catchUpBase(str(0), str(1), str(2), { fetched: args[3] as boolean })
    case 'uncommittedFiles': return pr.uncommittedFiles(str(0))
    case 'projectRepo': {
      const r = await board.projectRepo(str(0))
      return r ? { ...r.repo, remote: r.remote } : null
    }
    case 'listBoard': return board.listBoard(args[0])
    case 'boardDetail': return board.boardDetail(args[0])
    case 'prStart': return board.prStart(args[0])
    case 'shipPreflight': return ship.shipPreflight(args[0])
    case 'shipToMain': return ship.shipToMain(args[0])
    case 'pushBaseAgain': return ship.pushBaseAgain(args[0])
    case 'syncWorktree': return ship.syncWorktree(args[0])
    case 'pullWorktree': return ship.pullWorktree(args[0])
    case 'pullBaseWorktree': return ship.pullBaseWorktree(args[0])
    case 'uncommit': return ship.uncommit(args[0])
    case 'shipOperation': return ship.shipOperation(args[0])
    case 'writeShipText': {
      state.writer = true
      try {
        return await writer.writeShipText(args[0])
      } finally {
        state.writer = false
      }
    }
    default: throw new Error(`unknown call ${fn}`)
  }
}

const temp = realpathSync(mkdtempSync(join(tmpdir(), 'tr-gh-scenarios-')))
afterAll(() => rmSync(temp, { recursive: true, force: true }))
const realGit = execFileSync('/bin/sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim()

const placeholder = (text: string, root: string): string => text.split(root).join('<root>')
function rooted(value: unknown, root: string): unknown {
  if (typeof value === 'string') return value.split('<root>').join(root)
  if (Array.isArray(value)) return value.map((x) => rooted(x, root))
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, x]) => [k, rooted(x, root)]))
  return value
}

/** `@branch` arguments: that branch's commit (in repo) right before the call. */
function resolveHeads(value: unknown, repo: string): unknown {
  if (typeof value === 'string' && value.startsWith('@')) return execFileSync('git', ['rev-parse', value.slice(1)], { cwd: repo, encoding: 'utf8', env: { ...process.env, ...ENV } }).trim()
  if (Array.isArray(value)) return value.map((x) => resolveHeads(x, repo))
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, x]) => [k, resolveHeads(x, repo)]))
  return value
}

/** The records of a shim log, `<root>` for the folder and `XXXXXX` for a base rebase's random folder name, sorted. */
const records = (path: string, root: string): string[] =>
  readFileSync(path, 'utf8')
    .split('\x1d')
    .filter((r) => r !== '' && !r.includes('\x1f--version'))
    .map((r) =>
      placeholder(r, root)
        .replace(/wavi-base-rebase-[A-Za-z0-9]{6}/g, 'wavi-base-rebase-XXXXXX')
        .replace(/wavi-writer-[A-Za-z0-9]{6}/g, 'wavi-writer-XXXXXX')
    )
    .sort()

async function run(scenario: Scenario, index: number) {
  const root = join(temp, `s${index}`)
  mkdirSync(join(root, '.bin'), { recursive: true })
  mkdirSync(join(root, 'tmp'))
  writeFileSync(join(root, '.bin', 'git'), GIT_SHIM.split('<root>').join(root).split('<git>').join(realGit))
  writeFileSync(join(root, '.bin', 'gh'), GH_SHIM.split('<root>').join(root))
  chmodSync(join(root, '.bin', 'git'), 0o755)
  chmodSync(join(root, '.bin', 'gh'), 0o755)
  writeFileSync(join(root, '.agent'), AGENT_SHIM.split('<root>').join(root))
  chmodSync(join(root, '.agent'), 0o755)
  const scriptEnv = { ...process.env, ...ENV, WAVI_ROOT: root }
  execFileSync('/bin/sh', ['-c', PRELUDE + scenario.setup], { cwd: root, env: scriptEnv, stdio: 'pipe' })

  state.root = root
  vi.resetModules()
  const pr = await import('./pull-requests')
  const board = await import('./github-board')
  const ship = await import('./ship')
  const writer = await import('./pr-writer')
  const sent: unknown[] = []
  const watcher = { send: (_channel: string, payload: unknown) => sent.push(payload), isDestroyed: () => false }

  const saved = { ...process.env }
  for (const key of Object.keys(process.env)) if (key.startsWith('GIT_') || key.startsWith('GH_') || key === 'TR_GH') delete process.env[key]
  Object.assign(process.env, ENV, { PATH: `${root}/.bin:/usr/bin:/bin`, HOME: `${root}/home`, TMPDIR: `${root}/tmp` })
  const calls = []
  try {
    for (const c of scenario.calls) {
      if (c.before) execFileSync('/bin/sh', ['-c', PRELUDE + c.before], { cwd: root, env: scriptEnv, stdio: 'pipe' })
      const args = resolveHeads(rooted(c.args, root), join(root, 'repo')) as unknown[]
      writeFileSync(join(root, 'git.log'), '')
      writeFileSync(join(root, 'gh.log'), '')
      writeFileSync(join(root, 'agent.log'), '')
      state.confirm = c.confirm ?? true
      state.asked = []
      sent.length = 0
      let lines: string[]
      try {
        lines = summary(c.fn, await call(pr, board, ship, writer, watcher, c.fn, args))
      } catch (error) {
        lines = [`throws ${(error as Error).message}`]
      }
      lines = [...state.asked, ...lines, ...(sent.length ? [`sent ${sent.length}`] : [])]
      const agent = records(join(root, 'agent.log'), root)
      calls.push({
        fn: c.fn,
        args: c.args,
        ...(c.before ? { before: c.before } : {}),
        ...(c.confirm !== undefined ? { confirm: c.confirm } : {}),
        result: lines.map((line) => placeholder(line, root)),
        gh: records(join(root, 'gh.log'), root),
        git: records(join(root, 'git.log'), root),
        ...(agent.length > 0 ? { agent } : {})
      })
    }
  } finally {
    pr.unwatch(watcher)
    for (const key of Object.keys(process.env)) if (!(key in saved)) delete process.env[key]
    Object.assign(process.env, saved)
  }
  return { name: scenario.name, setup: scenario.setup, calls }
}

async function compute() {
  const scenarios = []
  for (const [index, scenario] of SCENARIOS.entries()) scenarios.push(await run(scenario, index))
  return {
    note: 'Each scenario: write the shims to <root>/.bin (git and gh, `<root>` and `<git>` (the real git) filled in) and the agent shim to <root>/.agent (`<root>` filled in, mode 755) and make <root>/tmp, run `prelude + setup` with /bin/sh in a fresh folder <root> (env applied, WAVI_ROOT=<root>), then each call with fresh module state per scenario (`before` first, the same way, outside the logs) while the environment is env + PATH=<root>/.bin:/usr/bin:/bin + HOME=<root>/home + TMPDIR=<root>/tmp and the login shell PATH is <root>/.bin:<root>/login:/usr/bin:/bin; pr-writer\'s search PATH is <root>/login (fails when it finds an agent elsewhere). `args` hold `<root>` for the folder and `@branch` for that branch commit (in repo) right before the call; `confirm` answers the push question (default yes). `result` is the summary lines of GhScenarioTests.swift (`asked …` first: the push question; `sent N` last: statuses sent to the watcher); `gh` and `git` list every run of the call, sorted: cwd, then \\x1f + each argument, then \\x1e + the variables of ghVars / gitVars each followed by | (~ for unset), with `wavi-base-rebase-XXXXXX` / `wavi-writer-XXXXXX` for the random name of a base rebase\'s / writer run\'s temp folder; `agent` (only when the agent shim ran) lists its runs the same way; `git --version` is left out',
    env: ENV,
    ghVars: GH_VARS,
    gitVars: GIT_VARS,
    shims: { git: GIT_SHIM, gh: GH_SHIM, agent: AGENT_SHIM },
    prelude: PRELUDE,
    scenarios
  }
}

describe('gh scenario vectors', () => {
  it('match the file the Swift tests replay', async () => {
    const json = `${JSON.stringify(await compute(), null, 2)}\n`
    expect(state.escaped).toEqual([])
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, json)
    expect(readFileSync(FILE, 'utf8')).toBe(json)
  }, 180_000)

  it('fail when the writer finds an agent outside the scenario folder', async () => {
    // A fake codex in a second temp folder, outside the scenario folder: the guard has to report it.
    const root = join(temp, 'escape')
    const outside = realpathSync(mkdtempSync(join(tmpdir(), 'tr-gh-escape-')))
    try {
      mkdirSync(join(root, 'login'), { recursive: true })
      execFileSync('/bin/sh', ['-c', 'git init -q -b main repo && git -C repo commit -q --allow-empty -m init'], { cwd: root, env: { ...process.env, ...ENV }, stdio: 'pipe' })
      writeFileSync(join(outside, 'codex'), '#!/bin/sh\nexit 1\n')
      chmodSync(join(outside, 'codex'), 0o755)
      Object.assign(state, { root, writer: true, writerPath: `${root}/login:${outside}`, escaped: [] })
      vi.resetModules()
      const writer = await import('./pr-writer')
      const repo = join(root, 'repo')
      // A.txt does not exist: no diff, so the writer stops after looking for the agent and the fake never runs.
      expect(await writer.writeShipText({ root: repo, worktree: repo, kind: 'commit', agent: 'claude', paths: ['a.txt'] })).toMatchObject({ ok: false })
      expect(state.escaped).toContain(`folder ${outside}`)
      expect(state.escaped).toContain(`binary ${outside}/codex`)
    } finally {
      Object.assign(state, { writer: false, writerPath: '', escaped: [] })
      rmSync(outside, { recursive: true, force: true })
    }
  })
})
