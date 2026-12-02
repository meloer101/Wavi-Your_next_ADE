// What outlived the background review (removed in PRD v1.261): reading a headless run's JSON answer (AI 写) and an
// untracked file as a diff (the PR writer). Pure.

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

function finiteNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined
}

function jsonValues(raw: string): unknown[] {
  const trimmed = raw.trim()
  if (!trimmed) return []
  try {
    return [JSON.parse(trimmed) as unknown]
  } catch {
    const values: unknown[] = []
    for (const line of trimmed.split('\n')) {
      const text = line.trim()
      if (!text) continue
      try {
        values.push(JSON.parse(text) as unknown)
      } catch {
        // A JSONL stream can carry non-JSON log lines.
      }
    }
    return values
  }
}

function nestedMessage(value: unknown): string | null {
  if (!isRecord(value)) return null
  if (typeof value.text === 'string') return value.text
  if (isRecord(value.item) && typeof value.item.text === 'string') return value.item.text
  if (isRecord(value.message) && typeof value.message.content === 'string') return value.message.content
  return null
}

/**
 * Every JSON value a headless run may carry its answer in: Claude `--output-format json` (structured_output, plus
 * cost, duration and an error result) or Codex `-o` / agent_message text. Shared with AI 写 (PRD F16 v1.68).
 */
export function structuredCandidates(raw: string): { candidates: unknown[]; costUsd?: number; durationMs?: number; error?: string } {
  let costUsd: number | undefined
  let durationMs: number | undefined
  let error: string | undefined
  const candidates: unknown[] = []
  for (const value of jsonValues(raw)) {
    if (!isRecord(value)) continue
    costUsd = finiteNumber(value.total_cost_usd) ?? costUsd
    durationMs = finiteNumber(value.duration_ms) ?? durationMs
    if (value.is_error === true && typeof value.result === 'string') error = value.result
    if (typeof value.structured_output === 'string') {
      try {
        candidates.push(JSON.parse(value.structured_output) as unknown)
      } catch {
        candidates.push(value.structured_output)
      }
    } else if (value.structured_output !== undefined) candidates.push(value.structured_output)
    candidates.push(value)
    const text = nestedMessage(value)
    if (text) {
      try {
        candidates.push(JSON.parse(text) as unknown)
      } catch {
        candidates.push(text)
      }
    }
  }
  return { candidates, ...(costUsd !== undefined ? { costUsd } : {}), ...(durationMs !== undefined ? { durationMs } : {}), ...(error !== undefined ? { error } : {}) }
}

/** A new untracked file as a unified diff. */
export function untrackedFileDiff(path: string, content: string): string {
  const lines = content.split('\n')
  if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop()
  const body = lines.map((line) => `+${line}`).join('\n')
  const count = lines.length
  return [
    `diff --git a/${path} b/${path}`,
    'new file mode 100644',
    '--- /dev/null',
    `+++ b/${path}`,
    `@@ -0,0 +1,${count} @@`,
    body,
    ''
  ].join('\n')
}
