// Inputs and outputs of git-failures.ts for the native app's Swift port to replay (PRD §6.21). Recomputed by this test
// in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/git-failures.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/GitFailuresTests.swift.
//
// Every output below is classified at every step, with the base `main` (and the protection outputs with other bases
// too). The outputs are the fixtures of git-failures.test.ts, the gh / hook outputs of src/main/pull-requests.test.ts
// and src/main/ship.test.ts, and CAPTURED: real output of git 2.50.1 (Apple Git-155) and gh 2.92.0 in throwaway repos
// under $TMPDIR (GIT_CONFIG_GLOBAL=/dev/null, GIT_CONFIG_NOSYSTEM=1, LC_ALL=C, fixed author and dates; the temp folder
// written as /tmp/w): a push rejected by a temp bare remote (fetch first, non-fast-forward), `pull --ff-only` of a
// diverged branch, merge / rebase / cherry-pick conflicts, a merge and a rebase over uncommitted changes, failing
// pre-commit / commit-msg / pre-push hooks and a remote pre-receive hook, a push without an upstream and from a
// detached HEAD, a pull without tracking, signing with `gpg.program=false`, no identity (`user.useConfigOnly`), nothing
// to commit, ssh with `GIT_SSH_COMMAND=false`, https to a closed local port, missing remotes, and read-only gh commands
// with an empty `GH_CONFIG_DIR` (not logged in).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import type { GitStep } from './git-failures'
import { packRuns } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/git-failures.json')

type Failures = typeof import('./git-failures')
let F: Failures
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  F = await import('./git-failures')
  ;({ setLang } = await import('./i18n'))
})

const STEPS: GitStep[] = ['commit', 'push', 'pull', 'merge', 'rebase', 'pr-create', 'pr-merge', 'fetch', 'pr-status']

// ── git-failures.test.ts ────────────────────────────────────────────────────────────────────────────────────────

const NON_FF_BRANCH = `To github.com:o/r.git
 ! [rejected]        feat/x -> feat/x (non-fast-forward)
error: failed to push some refs to 'github.com:o/r.git'
hint: Updates were rejected because the tip of your current branch is behind
hint: its remote counterpart. If you want to integrate the remote changes,
hint: use 'git pull' before pushing again.`

const FETCH_FIRST_BASE = `To https://github.com/o/r.git
 ! [rejected]        main -> main (fetch first)
error: failed to push some refs to 'https://github.com/o/r.git'
hint: Updates were rejected because the remote contains work that you do not
hint: have locally. This is usually caused by another repository pushing to
hint: the same ref.`

const GH006 = `remote: error: GH006: Protected branch update failed for refs/heads/main.
remote: error: Changes must be made through a pull request.
To github.com:o/r.git
 ! [remote rejected] main -> main (protected branch hook declined)
error: failed to push some refs to 'github.com:o/r.git'`

const GH013 = `remote: error: GH013: Repository rule violations found for refs/heads/develop.
remote: Review all repository rules at https://github.com/o/r/rules?ref=refs%2Fheads%2Fdevelop
remote: - Changes must be made through a pull request.
To github.com:o/r.git
 ! [remote rejected] develop -> develop (push declined due to repository rule violations)
error: failed to push some refs to 'github.com:o/r.git'`

const GITLAB_PROTECTED = `remote: GitLab: You are not allowed to push code to protected branches on this project.
To gitlab.com:o/r.git
 ! [remote rejected] main -> main (pre-receive hook declined)
error: failed to push some refs to 'gitlab.com:o/r.git'`

const PRE_RECEIVE = `remote: error: File big.bin is 120.00 MB; this exceeds the file size limit of 100.00 MB
To example.com:o/r.git
 ! [remote rejected] feat/x -> feat/x (pre-receive hook declined)
error: failed to push some refs to 'example.com:o/r.git'`

const HUSKY9_PRE_PUSH = `> app@1.0.0 test
> vitest run

 FAIL  src/a.test.ts > adds
husky - pre-push script failed (code 1)
error: failed to push some refs to 'github.com:o/r.git'`

const PLAIN_PRE_PUSH = `Running tests before push…
1 test failed
error: failed to push some refs to 'github.com:o/r.git'`

const HUSKY8_PRE_COMMIT = `✖ eslint --fix:
/w/src/a.ts
  3:7  error  'x' is assigned a value but never used  no-unused-vars
husky - pre-commit hook exited with code 1 (error)`

const HUSKY_COMMIT_MSG = `⧗   input: wip
✖   subject may not be empty [subject-empty]
husky - commit-msg script failed (code 1)`

const PRE_COMMIT_FRAMEWORK = `trim trailing whitespace.................................................Failed
- hook id: trailing-whitespace
- exit code: 1
- files were modified by this hook`

const AUTH = {
  https: `remote: Invalid username or password.
fatal: Authentication failed for 'https://github.com/o/r.git/'`,
  publickey: `git@github.com: Permission denied (publickey).
fatal: Could not read from remote repository.

Please make sure you have the correct access rights
and the repository exists.`,
  username: "fatal: could not read Username for 'https://github.com': terminal prompts disabled",
  forbidden: `remote: Permission to o/r.git denied to someone.
fatal: unable to access 'https://github.com/o/r.git/': The requested URL returned error: 403`,
  agent: `sign_and_send_pubkey: signing failed for ED25519 "/Users/u/.ssh/id_ed25519" from agent: agent refused operation
git@github.com: Permission denied (publickey).
fatal: Could not read from remote repository.`,
  sshKey: `Load key "/Users/u/.ssh/id_ed25519": incorrect passphrase supplied to decrypt private key
git@github.com: Permission denied (publickey).`
}

const SIGNING = {
  gpg: `error: gpg failed to sign the data
fatal: failed to write commit object`,
  ssh: `error: Load key "/Users/u/.ssh/id_ed25519": incorrect passphrase supplied to decrypt private key?

fatal: failed to write commit object`,
  pinentry: `gpg: signing failed: Inappropriate ioctl for device
gpg: signing failed: Inappropriate ioctl for device
error: gpg failed to sign the data
fatal: failed to write commit object`,
  noGpg: `error: cannot run gpg: No such file or directory
error: gpg failed to sign the data
fatal: failed to write commit object`
}

const NO_REMOTE = {
  origin: `fatal: 'origin' does not appear to be a git repository
fatal: Could not read from remote repository.

Please make sure you have the correct access rights
and the repository exists.`,
  destination: `fatal: No configured push destination.
Either specify the URL from the command-line or configure a remote repository using

    git remote add <name> <url>`
}

const NETWORK = {
  https: "fatal: unable to access 'https://github.com/o/r.git/': Could not resolve host: github.com",
  ssh: `ssh: connect to host github.com port 22: Connection timed out
fatal: Could not read from remote repository.

Please make sure you have the correct access rights
and the repository exists.`,
  hostname: `ssh: Could not resolve hostname github.com: nodename nor servname provided, or not known
fatal: Could not read from remote repository.`,
  connect: "fatal: unable to access 'https://github.com/o/r.git/': Failed to connect to github.com port 443 after 75004 ms: Couldn't connect to server",
  gh: `error connecting to api.github.com
check your internet connection or https://githubstatus.com`
}

const GH_NOT_GITHUB = 'none of the git remotes configured for this repository point to a known GitHub host. To tell gh about a new GitHub host, please use `gh auth login`'
const GH_NO_PR = 'no pull requests found for branch "feat/x"'
const GH_SIGNED_OUT = `To get started with GitHub CLI, please run:  gh auth login
Alternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.`

const DIVERGED = `hint: Diverging branches can't be fast-forwarded, you need to either:
hint:
hint: 	git merge --no-ff
hint:
hint: or:
hint:
hint: 	git rebase
hint:
fatal: Not possible to fast-forward, aborting.`

const DIRTY = `error: Your local changes to the following files would be overwritten by merge:
	src/a.ts
Please commit your changes or stash them before you merge.
Aborting`

const CONFLICT = `Auto-merging src/a.ts
CONFLICT (content): Merge conflict in src/a.ts
Auto-merging src/b.ts
CONFLICT (modify/delete): src/b.ts deleted in main and modified in HEAD.
Automatic merge failed; fix conflicts and then commit the result.`

const PASSED_VERBOSE = `check yaml...............................................................Passed
- hook id: check-yaml
- duration: 0.03s`

const SECRET_BRANCH = `remote: error: GH013: Repository rule violations found for refs/heads/wavi/fix-login.
remote: - GITHUB PUSH PROTECTION
remote:   Push cannot contain secrets
To github.com:o/r.git
 ! [remote rejected] wavi/fix-login -> wavi/fix-login (push declined due to repository rule violations)
error: failed to push some refs to 'github.com:o/r.git'`

const SECRET_ON_BASE = `remote: error: GH013: Repository rule violations found for refs/heads/main.
remote:
remote: - GITHUB PUSH PROTECTION
remote:   —————————————————————————————————————————
remote:     Resolve the following violations before pushing again
remote:
remote:     - Push cannot contain secrets
To github.com:o/r.git
 ! [remote rejected] main -> main (push declined due to repository rule violations)
error: failed to push some refs to 'github.com:o/r.git'`

const LOCATIONS = Array.from({ length: 60 }, (_, i) => `remote:       - commit: ${String(i).padStart(40, 'a')}\nremote:         path: config/keys-${i}.json:1`).join('\n')
const HOOK_CHATTER = Array.from({ length: 50 }, (_, i) => `remote: [audit] checked file ${i}`).join('\n')

const FIXTURES: Record<string, string> = {
  NON_FF_BRANCH,
  FETCH_FIRST_BASE,
  GH006,
  GH013,
  GITLAB_PROTECTED,
  PRE_RECEIVE,
  HUSKY9_PRE_PUSH,
  PLAIN_PRE_PUSH,
  HUSKY8_PRE_COMMIT,
  HUSKY_COMMIT_MSG,
  PRE_COMMIT_FRAMEWORK,
  ...Object.fromEntries(Object.entries(AUTH).map(([k, v]) => [`AUTH.${k}`, v])),
  ...Object.fromEntries(Object.entries(SIGNING).map(([k, v]) => [`SIGNING.${k}`, v])),
  ...Object.fromEntries(Object.entries(NO_REMOTE).map(([k, v]) => [`NO_REMOTE.${k}`, v])),
  ...Object.fromEntries(Object.entries(NETWORK).map(([k, v]) => [`NETWORK.${k}`, v])),
  GH_NOT_GITHUB,
  GH_NO_PR,
  GH_SIGNED_OUT,
  DIVERGED,
  DIRTY,
  CONFLICT,
  'protected base, no ref': 'remote: error: GH006: Protected branch update failed.',
  'pre-commit framework on a push': `mypy.....................................................................Failed
- hook id: mypy
- exit code: 1
error: failed to push some refs to 'github.com:o/r.git'`,
  'pre-push hook: connection refused': "dial tcp 127.0.0.1:5432: connect: connection refused\nerror: failed to push some refs to '../r.git'",
  'pre-push hook: authentication': "Authentication failed for user test\nerror: failed to push some refs to '../r.git'",
  'pre-push hook: no repository': "fatal: 'db' does not appear to be a git repository\nerror: failed to push some refs to '../r.git'",
  'RPC failed': "error: RPC failed; HTTP 500 curl 22 The requested URL returned error: 500\nfatal: the remote end hung up unexpectedly\nerror: failed to push some refs to 'https://github.com/o/r.git'",
  'hook: connection refused': 'dial tcp 127.0.0.1:5432: connect: connection refused',
  'hook: authentication': 'Authentication failed for the test database',
  'hook: origin missing': "fatal: 'origin' does not appear to be a git repository",
  'hook: GH006': 'remote: error: GH006: Protected branch update failed for refs/heads/main.',
  'verbose hook passed, then signing': `${PASSED_VERBOSE}\nerror: gpg failed to sign the data\nfatal: failed to write commit object`,
  'verbose hook passed, then network': `${PASSED_VERBOSE}\nssh: Could not resolve hostname github.com: nodename nor servname provided, or not known\nfatal: Could not read from remote repository.`,
  'verbose hook failed': 'mypy.....................................................................Failed\n- hook id: mypy\n- duration: 1.2s\n- exit code: 1',
  'framework modified files': 'ruff format..............................................................Failed\n- hook id: ruff-format\n- files were modified by this hook',
  'object write permission': 'error: insufficient permission for adding an object to repository database .git/objects\nfatal: failed to write commit object',
  'gh 401': 'HTTP 401: Bad credentials (https://api.github.com/graphql)\nTry authenticating with:  gh auth login',
  'GraphQL error': 'GraphQL: Something went wrong',
  'rebase unstaged': 'error: cannot rebase: You have unstaged changes.\nerror: Please commit or stash them.',
  'could not apply': 'error: could not apply 1a2b3c4... add x\nhint: Resolve all conflicts manually',
  'unknown with tail': 'Enumerating objects: 5, done.\nerror: something odd happened\nmore detail',
  empty: '',
  'nothing added': 'nothing added',
  'GraphQL odd': 'GraphQL: odd',
  'error odd': 'error: odd',
  'Not possible to fast-forward': 'fatal: Not possible to fast-forward, aborting.',
  'protection: pull request': 'remote: error: Changes must be made through a pull request.',
  'protection: hook declined': ' ! [remote rejected] main -> main (protected branch hook declined)',
  'protection: status check': 'remote: error: Required status check "test" is expected.',
  'protection: status checks failing': 'remote: error: required status checks are failing',
  'protection: rules': 'remote: error: push blocked by branch protection rules',
  'protection: GH013 main': 'remote: error: GH013: Repository rule violations found for refs/heads/main.',
  'protection: GitLab': 'remote: GitLab: You are not allowed to push code to protected branches on this project.',
  'secret on the session branch': SECRET_BRANCH,
  'unsigned on feat': 'remote: error: GH013: Repository rule violations found.\n ! [remote rejected] feat -> feat (push declined due to repository rule violations)\nremote: - Commits must have verified signatures.',
  'other rule on feat': 'remote: error: GH013: Repository rule violations found.\n ! [remote rejected] feat -> feat (push declined due to repository rule violations)\nremote: - Changes must be made through a pull request.',
  'secret on the base': SECRET_ON_BASE,
  GH009: 'remote: error: GH009: Secrets detected! This push failed.\n ! [remote rejected] main -> main (pre-receive hook declined)',
  'unsigned on the base': `remote: error: GH013: Repository rule violations found for refs/heads/main.
remote: - Commits must have verified signatures.
 ! [remote rejected] main -> main (push declined due to repository rule violations)
error: failed to push some refs to 'github.com:o/r.git'`,
  'protected and unsigned': 'remote: error: GH006: Protected branch update failed for refs/heads/main.\nremote: error: Commits must have verified signatures.',
  'secrets past the tail': `remote: error: GH013: Repository rule violations found for refs/heads/feat.
remote: - GITHUB PUSH PROTECTION
remote:     - Push cannot contain secrets
remote:       —— AWS Access Key ————————————————————
${LOCATIONS}
To github.com:o/r.git
 ! [remote rejected] feat -> feat (push declined due to repository rule violations)
error: failed to push some refs to 'github.com:o/r.git'`,
  'login before hook chatter': `remote: Invalid username or token. Password authentication is not supported for Git operations.\nfatal: Authentication failed for 'https://github.com/o/r.git/'\n${HOOK_CHATTER}`,
  'merge status check': 'GraphQL: Required status check "test" is expected. (mergePullRequest)',
  'commit hook: psql': 'psql: error: connection to server on socket failed: Connection refused',
  'commit hook: ignore permission': "warning: unable to access '/Users/u/.config/git/ignore': Permission denied\nerror: odd",
  'commit hook: rejected': ' ! [rejected]        feat -> feat (non-fast-forward)',
  'commit hook: pre-receive words': 'remote rejected (pre-receive hook declined)',
  'identity: tell me': `Author identity unknown

*** Please tell me who you are.

Run

  git config --global user.email "you@example.com"
  git config --global user.name "Your Name"

fatal: unable to auto-detect email address (got 'm@host.(none)')`,
  'identity: empty ident': 'fatal: empty ident name (for <m@host>) not allowed',
  'tail: colors and 60 lines': `\u001b[31m${Array.from({ length: 60 }, (_, i) => `line ${i}`).join('\n')}\u001b[0m\n\n`,
  'tail: CRLF and BEL': 'a\r\nb\u0007',
  // src/main/pull-requests.test.ts and src/main/ship.test.ts
  'gh: base branch modified': 'GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)',
  'gh: query failed': 'GraphQL: Something went wrong while executing your query.',
  'gh: SAML': 'GraphQL: Resource protected by organization SAML enforcement.',
  'gh: 502': 'HTTP 502: Bad Gateway',
  'pre-commit lint': 'lint: 2 problems in b.txt',
  'one-line protected base': 'To github.com:acme/widget.git ! [remote rejected] main -> main (protected branch hook declined) error: failed to push some refs',
  'fetch first, short': ' ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs',
  'could not read': 'fatal: Could not read from remote repository.',
  // Edges of the rules: carriage-return progress, a hook name inside a word, case, the error prefix.
  'progress then error': 'Counting objects: 10%\rCounting objects: 100%\r\nerror: odd one',
  'hook name in a word': 'xpre-push hook declined\nsomepre-commit hooks ran',
  'upper-case network': 'FATAL: COULD NOT RESOLVE HOST: github.com',
  'error prefix only': 'error:   \nfatal:\tlast words',
  'long summary': `fatal: ${'x'.repeat(250)}`,
  'osc and csi': '\u001b]0;title\u0007\u001b[1;31merror: colored\u001b[0m\u001b(B',
  'line separator': 'first CONFLICT (content): x',
  'unicode around words': 'ſignature: Authentication failed',
  'husky unknown hook': 'husky - pre-rebase hook exited with code 1'
}

const CAPTURED: Record<string, string> = {
  "cherry-pick-conflict": "Auto-merging f.txt\nCONFLICT (content): Merge conflict in f.txt\nerror: could not apply 333acdf... theirs\nhint: After resolving the conflicts, mark them with\nhint: \"git add/rm <pathspec>\", then run\nhint: \"git cherry-pick --continue\".\nhint: You can instead skip this commit with \"git cherry-pick --skip\".\nhint: To abort and get back to the state before \"git cherry-pick\",\nhint: run \"git cherry-pick --abort\".\nhint: Disable this message with \"git config set advice.mergeConflict false\"\n",
  "commit-identity": "Author identity unknown\n\n*** Please tell me who you are.\n\nRun\n\n  git config --global user.email \"you@example.com\"\n  git config --global user.name \"Your Name\"\n\nto set your account's default identity.\nOmit --global to set the identity only in this repository.\n\nfatal: no email was given and auto-detection is disabled\n",
  "commit-msg-hook": "subject must be lower case\n",
  "commit-nothing": "On branch feat\nnothing to commit, working tree clean\n",
  "commit-pre-commit-hook": "lint: 2 problems in f.txt\n",
  "commit-signing": "error: gpg failed to sign the data:\n(no gpg output)\nfatal: failed to write commit object\n",
  "fetch-https-refused": "fatal: unable to access 'https://127.0.0.1:9/o/r.git/': Failed to connect to 127.0.0.1 port 9 after 0 ms: Couldn't connect to server\n",
  "fetch-missing-remote": "fatal: 'upstream' does not appear to be a git repository\nfatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n",
  "fetch-no-origin": "fatal: 'origin' does not appear to be a git repository\nfatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n",
  "fetch-ssh-unreachable": "fatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n",
  "gh-auth-status-signed-out": "You are not logged into any GitHub hosts. To log in, run: gh auth login\n",
  "gh-pr-list-local-remote": "To get started with GitHub CLI, please run:  gh auth login\nAlternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.\n",
  "gh-pr-list-signed-out": "To get started with GitHub CLI, please run:  gh auth login\nAlternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.\n",
  "gh-pr-view-signed-out": "To get started with GitHub CLI, please run:  gh auth login\nAlternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.\n",
  "merge-conflict": "Auto-merging f.txt\nCONFLICT (content): Merge conflict in f.txt\nAutomatic merge failed; fix conflicts and then commit the result.\n",
  "merge-dirty": "error: Your local changes to the following files would be overwritten by merge:\n\tf.txt\nPlease commit your changes or stash them before you merge.\nAborting\nMerge with strategy ort failed.\n",
  "pull-ff-only-diverged": "hint: Diverging branches can't be fast-forwarded, you need to either:\nhint:\nhint: \tgit merge --no-ff\nhint:\nhint: or:\nhint:\nhint: \tgit rebase\nhint:\nhint: Disable this message with \"git config set advice.diverging false\"\nfatal: Not possible to fast-forward, aborting.\n",
  "pull-no-tracking": "There is no tracking information for the current branch.\nPlease specify which branch you want to merge with.\nSee git-pull(1) for details.\n\n    git pull <remote> <branch>\n\nIf you wish to set tracking information for this branch you can do so with:\n\n    git branch --set-upstream-to=origin/<branch> feat\n\n",
  "push-detached": "fatal: You are not currently on a branch.\nTo push the history leading to the current (detached HEAD)\nstate now, use\n\n    git push origin HEAD:<name-of-remote-branch>\n\n",
  "push-fetch-first": "To /tmp/w/remote.git\n ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs to '/tmp/w/remote.git'\nhint: Updates were rejected because the remote contains work that you do not\nhint: have locally. This is usually caused by another repository pushing to\nhint: the same ref. If you want to integrate the remote changes, use\nhint: 'git pull' before pushing again.\nhint: See the 'Note about fast-forwards' in 'git push --help' for details.\n",
  "push-no-destination": "fatal: No configured push destination.\nEither specify the URL from the command-line or configure a remote repository using\n\n    git remote add <name> <url>\n\nand then push using the remote name\n\n    git push <name>\n\n",
  "push-no-upstream": "fatal: The current branch feat has no upstream branch.\nTo push the current branch and set the remote as upstream, use\n\n    git push --set-upstream origin feat\n\nTo have this happen automatically for branches without a tracking\nupstream, see 'push.autoSetupRemote' in 'git help config'.\n\n",
  "push-non-fast-forward": "To /tmp/w/remote.git\n ! [rejected]        main -> main (non-fast-forward)\nerror: failed to push some refs to '/tmp/w/remote.git'\nhint: Updates were rejected because the tip of your current branch is behind\nhint: its remote counterpart. If you want to integrate the remote changes,\nhint: use 'git pull' before pushing again.\nhint: See the 'Note about fast-forwards' in 'git push --help' for details.\n",
  "push-pre-push-hook": "Running tests before push\n1 test failed\nerror: failed to push some refs to '/tmp/w/remote.git'\n",
  "push-pre-receive-declined": "remote: error: File big.bin is 120.00 MB; this exceeds the file size limit        \nTo /tmp/w/remote.git\n ! [remote rejected] feat -> feat (pre-receive hook declined)\nerror: failed to push some refs to '/tmp/w/remote.git'\n",
  "push-ssh-unreachable": "fatal: Could not read from remote repository.\n\nPlease make sure you have the correct access rights\nand the repository exists.\n",
  "rebase-conflict": "Rebasing (1/1)\nAuto-merging f.txt\nCONFLICT (content): Merge conflict in f.txt\nerror: could not apply 105d256... ours\nhint: Resolve all conflicts manually, mark them as resolved with\nhint: \"git add/rm <conflicted_files>\", then run \"git rebase --continue\".\nhint: You can instead skip this commit: run \"git rebase --skip\".\nhint: To abort and get back to the state before \"git rebase\", run \"git rebase --abort\".\nhint: Disable this message with \"git config set advice.mergeConflict false\"\nCould not apply 105d256... # ours\n",
  "rebase-dirty": "error: cannot rebase: You have unstaged changes.\nerror: Please commit or stash them.\n",
}

/** Outputs whose verdict names a ref: also classified against these bases. */
const OTHER_BASES: Record<string, string[]> = {
  GH006: ['develop'],
  GH013: ['develop'],
  FETCH_FIRST_BASE: ['develop'],
  NON_FF_BRANCH: ['feat/x'],
  'protection: hook declined': ['develop'],
  'protection: GH013 main': ['develop'],
  'secret on the session branch': ['wavi/fix-login'],
  'unsigned on feat': ['feat'],
  'other rule on feat': ['feat'],
  'protected base, no ref': ['develop'],
  CONFLICT: ['release/1.0'],
  'push-fetch-first': ['develop'],
  'push-non-fast-forward': ['develop']
}

function compute() {
  const run = <T>(lang: Lang, fn: () => T): T => {
    setLang(lang)
    try {
      return fn()
    } finally {
      setLang('zh')
    }
  }
  const outputs = { ...FIXTURES, ...Object.fromEntries(Object.entries(CAPTURED).map(([k, v]) => [`captured ${k}`, v])) }
  const cases = Object.keys(outputs).flatMap((name) =>
    ['main', ...(OTHER_BASES[name.replace(/^captured /, '')] ?? [])].flatMap((base) =>
      STEPS.map((step) => {
        const zh = run('zh', () => F.classifyGitFailure(step, outputs[name]!, { base }))
        const en = run('en', () => F.classifyGitFailure(step, outputs[name]!, { base }))
        expect({ ...en, message: zh.message }).toEqual(zh)
        return { output: name, step, base, kind: zh.kind, next: zh.next, tail: zh.tail, zh: zh.message, en: en.message }
      })
    )
  )
  return { tailLines: F.FAILURE_TAIL_LINES, outputs, cases }
}

describe('git-failures vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/git-failures.json is what the TS computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
