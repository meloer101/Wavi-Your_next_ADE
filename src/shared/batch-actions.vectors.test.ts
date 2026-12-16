// Inputs and outputs of batch-actions.ts's 发送消息 half for the native app's Swift port to replay (PRD §6.21).
// Recomputed by this test in both languages, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/batch-actions.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/BatchActionsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from './i18n'
import type { BatchCandidate } from './batch-actions'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/batch-actions.json')

type BatchModule = typeof import('./batch-actions')
let B: BatchModule
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  B = await import('./batch-actions')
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
const both = <T>(fn: () => T) => ({ zh: inLang('zh', fn), en: inLang('en', fn) })

const c = (id: string, kind: BatchCandidate['kind'], title: string, status: BatchCandidate['status'], phase?: BatchCandidate['phase']): BatchCandidate => ({
  id,
  kind,
  title,
  status,
  ...(phase ? { phase } : {})
})

const PICKS: BatchCandidate[][] = [
  [],
  [c('a', 'claude', '登录页', 'idle')],
  [c('a', 'claude', '登录页（feat/login）', 'running'), c('b', 'codex', '登录页（fix/login）', 'needs_you'), c('c', 'gemini', 'Fix tests', 'done_unread')],
  [c('a', 'shell', '终端', 'idle'), c('b', 'opencode', 'refactor', 'error'), c('c', 'qwen', '修复登录', 'exited')],
  [c('a', 'kimi', 'one', 'idle', 'exited'), c('b', 'shell', 'zsh', 'running'), c('c', 'shell', 'zsh 2', 'idle'), c('d', 'cursor', 'two', 'idle', 'not-started')],
  [c('a', 'shell', 'only a terminal', 'idle')],
  [c('a', 'pi', 'p', 'running', 'starting'), c('b', 'droid', 'd', 'idle', 'ready'), c('c', 'amp', 'a', 'exited', 'ready')]
]

const TEXTS = [
  'go on',
  '  two\n\nlines\there  ',
  'x'.repeat(170),
  '中文'.repeat(90),
  '😀'.repeat(161),
  'a'.repeat(160)
]

const RESULTS: { done: number; failures: { title: string; message: string }[] }[] = [
  { done: 3, failures: [] },
  { done: 0, failures: [] },
  { done: 2, failures: [{ title: '修复登录', message: '终端里有确认框' }] },
  { done: 1, failures: [{ title: 'a', message: 'x' }, { title: 'b', message: 'y' }] }
]

function compute() {
  return {
    plan: PICKS.map((candidates) => ({
      candidates,
      ...both(() => {
        const plan = B.batchPlan('send', candidates)
        return {
          targets: plan.targets.map((t) => t.id),
          skipped: plan.skipped.map((s) => ({ id: s.candidate.id, reason: s.reason })),
          label: B.batchButtonLabel('send', plan.targets.length),
          skippedText: B.skippedText(plan),
          recipients: B.recipientsLine(plan),
          confirmation: TEXTS.map((text) => B.batchConfirmation(plan, text))
        }
      })
    })),
    texts: TEXTS,
    result: RESULTS.map((r) => ({ ...r, ...both(() => B.batchResultText('send', r.done, r.failures)) })),
    maxText: B.MAX_BROADCAST_TEXT
  }
}

describe('batch-actions vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/batch-actions.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 1) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
