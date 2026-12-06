// AI 写 (PRD F16 v1.68): gathers the git material for a commit message or a PR title / body and runs the user's own
// Claude / Codex headlessly over it (src/shared/ship-writer.ts has the prompt, argv and parsing). One run per worktree
// and kind (commit message / PR text): asking again cancels the earlier one. Nothing is committed or sent here — the text goes back to the sheet's fields.
import { HEADLESS_AGENTS } from '@shared/agents'
import { spawn, type ChildProcess } from 'node:child_process'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { StringDecoder } from 'node:string_decoder'
import { app, ipcMain } from 'electron'
import { untrackedFileDiff } from '@shared/background-review'
import { commitSubject, PR_IPC } from '@shared/pull-requests'
import {
  commitConventions,
  parseWriteRequest,
  parseWriterOutput,
  schemaFor,
  WRITER_DIFF_CHARS,
  writerArgv,
  writerPrompt,
  type WriteRequest,
  type WriteResult,
  type WriterAgent,
  type WriterMaterial
} from '@shared/ship-writer'
import { buildPtyEnv } from '../pty-host/env'
import { executableOnPath } from './agents-installed'
import { baseRemoteFor } from './git/remote'
import { git, gitOut, refExists, searchPath } from './git/run'
import { branchInfo, prTemplate, uncommittedFiles } from './pull-requests'
import { isQuitting } from './quit'
import { getSettings } from './settings'
import { isProjectRoot } from './workspace-store'
import { killGroup } from './git/run'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: {
    binaryFile: (path: string) => `新文件 ${path}（二进制）`,
  },
  en: {
    binaryFile: (path: string) => `New file ${path} (binary)`,
  }
})

/** A commit or a PR is waiting on this text: after 30 s the file names stand in (PRD F16 v1.257). */
const RUN_TIMEOUT_MS = 30_000
const KILL_GRACE_MS = 2_000
const MAX_STDOUT = 2 * 1024 * 1024
/** Untracked files read into a commit diff: at most this many, each cut to this size. */
const MAX_UNTRACKED_FILES = 40
const MAX_UNTRACKED_BYTES = 8 * 1024

const running = new Map<string, ChildProcess>()

const FAILED: WriteResult = { ok: false }

/** The caller falls back to its own text; why the writer gave none goes to the main-process log. */
function failed(why: string): WriteResult {
  console.warn('[pr-writer]', why)
  return FAILED
}

/** `git diff HEAD` of the ticked tracked files plus the start of each ticked untracked file. */
async function uncommittedDiff(cwd: string, paths: readonly string[]): Promise<string> {
  const wanted = new Set(paths)
  const files = (await uncommittedFiles(cwd)).filter((f) => wanted.has(f.path))
  const tracked = files.filter((f) => !f.untracked).flatMap((f) => (f.oldPath ? [f.oldPath, f.path] : [f.path]))
  const parts: string[] = []
  if (tracked.length > 0) {
    const ran = await git(cwd, ['diff', '--no-color', '--no-ext-diff', '-M', 'HEAD', '--', ...tracked], { env: { GIT_LITERAL_PATHSPECS: '1' } })
    if (ran.code === 0) parts.push(ran.stdout)
  }
  for (const file of files.filter((f) => f.untracked).slice(0, MAX_UNTRACKED_FILES)) {
    const content = await readFile(join(cwd, file.path))
      .then((buffer) => buffer.subarray(0, MAX_UNTRACKED_BYTES))
      .catch(() => null)
    if (!content) continue
    parts.push(content.includes(0) ? `${pick(M).binaryFile(file.path)}\n` : untrackedFileDiff(file.path, content.toString('utf8')))
  }
  return parts.join('\n')
}

async function conventions(cwd: string): Promise<string> {
  const texts = await Promise.all(['CLAUDE.md', 'AGENTS.md'].map((name) => readFile(join(cwd, name), 'utf8').then((t) => t.slice(0, 64 * 1024)).catch(() => '')))
  return commitConventions(texts.join('\n'))
}

async function material(request: WriteRequest, cwd: string, branch: string, base: string, remote: string | null): Promise<WriterMaterial> {
  const [recent, rules] = await Promise.all([
    gitOut(cwd, ['log', '--no-merges', '--max-count=10', '--format=%s']).then((out) => out.split('\n').filter(Boolean)),
    conventions(cwd)
  ])
  const pending = request.paths.length > 0 ? await uncommittedDiff(cwd, request.paths) : ''
  if (request.kind === 'commit') return { diff: pending, recentSubjects: recent, conventions: rules }
  const remoteBase = remote ? `refs/remotes/${remote}/${base}` : null
  const baseRef = remoteBase && (await refExists(cwd, remoteBase)) ? remoteBase : `refs/heads/${base}`
  const [subjects, diffstat, committed, template] = await Promise.all([
    gitOut(cwd, ['log', '--reverse', '--max-count=100', '--format=%s', `${baseRef}..refs/heads/${branch}`, '--']).then((out) => out.split('\n').filter(Boolean)),
    gitOut(cwd, ['diff', '--no-color', '--stat=120', `${baseRef}...refs/heads/${branch}`, '--']),
    gitOut(cwd, ['diff', '--no-color', '--no-ext-diff', '-M', `${baseRef}...refs/heads/${branch}`, '--']),
    prTemplate(cwd)
  ])
  const subject = request.pendingMessage ? commitSubject(request.pendingMessage) : ''
  return {
    // The branch's own diff first (cut to the budget), then the commit about to be made.
    diff: [committed.slice(0, WRITER_DIFF_CHARS), pending].filter(Boolean).join('\n'),
    recentSubjects: recent,
    subjects: subject ? [...subjects, subject] : subjects,
    diffstat,
    template,
    conventions: rules
  }
}

function run(key: string, binary: string, args: string[], prompt: string, cwd: string, env: NodeJS.ProcessEnv): Promise<{ stdout: string; cancelled: boolean }> {
  return new Promise((resolve) => {
    // A write asked for just before ⌘Q reaches here after before-quit stopped the runs: start nothing that would
    // outlive the app.
    if (isQuitting()) return resolve({ stdout: '', cancelled: true })
    const earlier = running.get(key)
    if (earlier) killGroup(earlier, 'SIGTERM')
    const child = spawn(binary, args, { cwd, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] })
    running.set(key, child)
    const out = new StringDecoder('utf8')
    let stdout = ''
    let cancelled = false
    let settled = false
    const timer = setTimeout(() => {
      killGroup(child, 'SIGTERM')
      setTimeout(() => killGroup(child, 'SIGKILL'), KILL_GRACE_MS).unref()
      // The commit is waiting: answer now and let the kill finish behind it (the child stays in `running` until it
      // closes, so quitting still stops it).
      if (settled) return
      settled = true
      resolve({ stdout: '', cancelled: false })
    }, RUN_TIMEOUT_MS)
    const finish = (): void => {
      clearTimeout(timer)
      const current = running.get(key) === child
      if (current) running.delete(key)
      if (settled) return
      settled = true
      if (!current) cancelled = true
      resolve({ stdout: stdout + out.end(), cancelled })
    }
    child.stdout?.on('data', (chunk: Buffer) => {
      if (stdout.length < MAX_STDOUT) stdout += out.write(chunk)
    })
    // Nobody reads it, but an unread pipe would block the child once it fills.
    child.stderr?.resume()
    child.once('error', finish)
    child.once('close', finish)
    child.stdin?.on('error', () => {})
    child.stdin?.end(prompt)
  })
}

/** Writes a commit message or a PR title / body for the sheet. */
export async function writeShipText(raw: unknown): Promise<WriteResult> {
  const request = parseWriteRequest(raw)
  if (!request || !isProjectRoot(request.root)) return failed('invalid request')
  const info = await branchInfo(request)
  if (!info) return failed('not a worktree of the project')
  if (!info.branch) return failed('detached HEAD')
  // A commit message describes only the ticked files: it is written on the base too (提交 in the main checkout).
  if (request.kind === 'pr' && (!info.base || info.base === info.branch)) return failed('no base other than the branch itself')
  const base = info.base ?? info.branch

  const path = await searchPath()
  const order: WriterAgent[] = [request.agent, ...HEADLESS_AGENTS.filter((a) => a !== request.agent)]
  const agent = order.find((name) => executableOnPath(path, name))
  if (!agent) return failed('neither claude nor codex is on PATH')
  const binary = executableOnPath(path, agent)!
  const settings = getSettings().pr
  const model = agent === 'claude' ? settings.writerClaudeModel : settings.writerCodexModel

  // The base as exit A and 创建 PR read it: on its own remote, not the one the branch was published to (a fork).
  const facts = await material(request, info.cwd, info.branch, base, await baseRemoteFor(info.cwd, info.branch, base))
  if (!facts.diff.trim()) return failed('no changes to describe')

  let dir: string | null = null
  try {
    dir = await mkdtemp(join(tmpdir(), 'wavi-writer-'))
    const schemaPath = join(dir, 'schema.json')
    const outputPath = join(dir, 'out.json')
    if (agent === 'codex') await writeFile(schemaPath, JSON.stringify(schemaFor(request.kind)))
    const argv = writerArgv({ agent, kind: request.kind, model, schemaPath, outputPath })
    const ran = await run(`${request.worktree}\0${request.kind}`, binary, argv.slice(1), writerPrompt(request.kind, facts), info.cwd, buildPtyEnv(process.env, { PATH: path }))
    if (ran.cancelled) return FAILED
    const output = agent === 'codex' ? await readFile(outputPath, 'utf8').catch(() => '') : ran.stdout
    const parsed = parseWriterOutput(request.kind, output || ran.stdout)
    if (!parsed.ok) return failed(`${agent} gave no usable text (${(output || ran.stdout).length} chars; timed out or failed when empty)`)
    return 'message' in parsed
      ? { ok: true, kind: 'commit', message: parsed.message }
      : { ok: true, kind: 'pr', title: parsed.title, body: parsed.body }
  } finally {
    if (dir) void rm(dir, { recursive: true, force: true }).catch(() => {})
  }
}

/** Stops the worktree's runs, if any (the sheet closed). */
export function cancelShipText(worktree: unknown): void {
  if (typeof worktree !== 'string') return
  for (const kind of ['commit', 'pr']) {
    const key = `${worktree}\0${kind}`
    const child = running.get(key)
    if (!child) continue
    running.delete(key)
    killGroup(child, 'SIGTERM')
  }
}

/** Stops every run: the agent is its own process group (detached), so it would outlive the app and keep spending. */
export function cancelAllShipText(): void {
  for (const [key, child] of running) {
    running.delete(key)
    killGroup(child, 'SIGTERM')
  }
}

export function registerPrWriter(): void {
  ipcMain.handle(PR_IPC.write, (_event, raw: unknown) => writeShipText(raw))
  ipcMain.on(PR_IPC.cancelWrite, (_event, worktree: unknown) => cancelShipText(worktree))
  app.on('before-quit', cancelAllShipText)
}
