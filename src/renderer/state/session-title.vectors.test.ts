// Inputs and outputs of workspace-model.ts `titleFromFirstPrompt` and `titleFromAgent` (a session's title from its
// first prompt, then from the agent's own name for the conversation, PRD F2) for the native app's Swift port to replay
// (PRD §6.21). `WAVI_WRITE_VECTORS=1 npx vitest run src/renderer/state/session-title.vectors.test.ts` writes the file
// after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/SessionTitleTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { AgentKind, Session } from '@shared/types'
import { titleFromAgent, titleFromFirstPrompt } from './workspace-model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/session-title.json')

const KINDS: AgentKind[] = ['claude', 'codex', 'gemini', 'shell']
const TITLES = ['Claude Code', 'Codex', 'Gemini CLI', '终端', 'Terminal', '修 登录 接口']
const SOURCES: Array<Session['titleSource']> = [undefined, 'prompt', 'agent', 'user']
const PROMPTS = [
  'fix the login bug',
  '\n\n   add  a\ttest   \nsecond line',
  '/clear\n修一下登录接口',
  '/model sonnet',
  '',
  '   \n  ',
  'a'.repeat(40),
  'b'.repeat(41),
  '把侧栏的会话标题改成 agent 起的名字，并且在用户自己改过名以后不要再覆盖它，谢谢你',
  '👩‍💻 emoji first ' + 'x'.repeat(40)
]
const AGENT_TITLES = ['Fix login bug', '修 登录 接口']

function compute() {
  const prompt: unknown[] = []
  const agent: unknown[] = []
  for (const kind of KINDS)
    for (const title of TITLES)
      for (const titleSource of SOURCES) {
        const session = { kind, title, titleSource }
        for (const p of PROMPTS) prompt.push({ kind, title, titleSource: titleSource ?? null, prompt: p, out: titleFromFirstPrompt(session, p) })
        for (const t of AGENT_TITLES) {
          const out = titleFromAgent(session, t)
          agent.push({ kind, title, titleSource: titleSource ?? null, agentTitle: t, out: out?.title ?? null })
        }
      }
  return { prompt, agent }
}

describe('session title vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/session-title.json is what the TS computes', () => {
    const now = JSON.stringify(compute()) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
