import { describe, expect, it } from 'vitest'
import { structuredCandidates, untrackedFileDiff } from './background-review'

describe('untrackedFileDiff', () => {
  it('writes a new file as a unified diff', () => {
    expect(untrackedFileDiff('a.ts', 'one\ntwo\n')).toBe('diff --git a/a.ts b/a.ts\nnew file mode 100644\n--- /dev/null\n+++ b/a.ts\n@@ -0,0 +1,2 @@\n+one\n+two\n')
  })
})

describe('structuredCandidates', () => {
  it('reads Claude’s structured_output with its cost, and an error result', () => {
    const out = structuredCandidates(JSON.stringify({ structured_output: { title: 't' }, total_cost_usd: 0.1, duration_ms: 5 }))
    expect(out.candidates[0]).toEqual({ title: 't' })
    expect(out).toMatchObject({ costUsd: 0.1, durationMs: 5 })
    expect(structuredCandidates(JSON.stringify({ is_error: true, result: 'no login' })).error).toBe('no login')
  })

  it('reads a Codex agent_message from a JSONL stream with log lines', () => {
    const raw = ['not json', JSON.stringify({ item: { type: 'agent_message', text: '{"title":"t"}' } })].join('\n')
    expect(structuredCandidates(raw).candidates).toContainEqual({ title: 't' })
  })
})
