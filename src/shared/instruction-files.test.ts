import { describe, expect, it } from 'vitest'
import { AGENT_SPECS, CLI_AGENTS } from './agents'
import { instructionFileOf, instructionRows } from './instruction-files'

const none = (): boolean => false

describe('instructionFileOf', () => {
  it('names the file of every agent that has one, and no other (PRD F27)', () => {
    const table = Object.fromEntries(CLI_AGENTS.map((id) => [id, instructionFileOf(id, none)]).filter(([, file]) => file !== null))
    expect(table).toEqual({
      claude: '.claude/CLAUDE.md',
      codex: '.codex/AGENTS.md',
      opencode: '.config/opencode/AGENTS.md',
      gemini: '.gemini/GEMINI.md',
      qwen: '.qwen/QWEN.md',
      pi: '.pi/agent/AGENTS.md',
      copilot: '.copilot/copilot-instructions.md',
      droid: '.factory/AGENTS.md',
      dsh: '.dsh/AGENTS.md'
    })
  })

  it('takes the Codex override when it exists', () => {
    expect(instructionFileOf('codex', (file) => file === '.codex/AGENTS.override.md')).toBe('.codex/AGENTS.override.md')
    expect(instructionFileOf('codex', () => true)).toBe(AGENT_SPECS.codex.instructionFile?.[0])
  })
})

describe('instructionRows', () => {
  it('lists the installed agents that have a file, in CLI_AGENTS order, saying which files exist', () => {
    const rows = instructionRows(
      { pi: true, claude: true, gemini: true, cursor: true, codex: false },
      (file) => file === '.claude/CLAUDE.md'
    )
    expect(rows).toEqual([
      { path: '~/.claude/CLAUDE.md', exists: true, agents: ['claude'] },
      { path: '~/.gemini/GEMINI.md', exists: false, agents: ['gemini'] },
      { path: '~/.pi/agent/AGENTS.md', exists: false, agents: ['pi'] }
    ])
  })

  it('merges agents that read the same file into one row', () => {
    const rows = instructionRows({ claude: true, codex: true, pi: true }, none, (agent) =>
      agent === 'claude' ? '.claude/CLAUDE.md' : '.shared/AGENTS.md'
    )
    expect(rows.map((row) => row.agents)).toEqual([['claude'], ['codex', 'pi']])
  })
})
