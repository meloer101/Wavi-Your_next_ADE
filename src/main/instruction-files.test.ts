import { chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { InstructionFileChange } from '@shared/instruction-files'
import { createInstructionFiles } from './instruction-files'

vi.mock('electron', () => ({ ipcMain: { handle: () => {}, on: () => {} } }))

let home = ''
let files: ReturnType<typeof createInstructionFiles>
const at = (relative: string): string => join(home, relative)
const put = (relative: string, text: string): void => {
  mkdirSync(dirname(at(relative)), { recursive: true })
  writeFileSync(at(relative), text)
}
const text = (relative: string): string => readFileSync(at(relative), 'utf8')

beforeEach(() => {
  home = mkdtempSync(join(tmpdir(), 'tr-instructions-'))
  files = createInstructionFiles(
    () => home,
    () => Promise.resolve({ claude: true, codex: true, cursor: true })
  )
})
afterEach(() => {
  files.unwatch()
  rmSync(home, { recursive: true, force: true })
})

describe('instruction files', () => {
  it('refuses anything but an agent that has a file', () => {
    for (const bad of ['nobody', 'cursor', 'shell', '../../etc/passwd', 1, null, undefined]) {
      expect(() => files.read(bad)).toThrow('unknown agent')
      expect(() => files.write(bad, 'x')).toThrow('unknown agent')
      expect(() => files.watch(bad, () => {})).toThrow('unknown agent')
    }
    expect(() => files.write('claude', 5)).toThrow('invalid text')
  })

  it('lists the installed agents that have a file', async () => {
    put('.claude/CLAUDE.md', 'hi')
    expect(await files.list()).toEqual([
      { path: '~/.claude/CLAUDE.md', exists: true, agents: ['claude'] },
      { path: '~/.codex/AGENTS.md', exists: false, agents: ['codex'] }
    ])
  })

  it('prefers the Codex override when it exists', () => {
    put('.codex/AGENTS.md', 'base')
    expect(files.read('codex')).toEqual({ text: 'base', exists: true })
    put('.codex/AGENTS.override.md', 'override')
    expect(files.read('codex')).toEqual({ text: 'override', exists: true })
    expect(files.write('codex', 'new')).toEqual({ ok: true, exists: true })
    expect(text('.codex/AGENTS.override.md')).toBe('new')
    expect(text('.codex/AGENTS.md')).toBe('base')
  })

  it('writes to the file that was read, although an override appeared since', () => {
    put('.codex/AGENTS.md', 'base')
    files.read('codex')
    put('.codex/AGENTS.override.md', 'override')
    files.write('codex', 'edited')
    expect(text('.codex/AGENTS.md')).toBe('edited')
    expect(text('.codex/AGENTS.override.md')).toBe('override')
  })

  it('creates the parent directories, but not for an empty first write', () => {
    expect(files.read('opencode')).toEqual({ text: '', exists: false })
    expect(files.write('opencode', '')).toEqual({ ok: true, exists: false })
    expect(existsSync(at('.config'))).toBe(false)
    expect(files.write('opencode', '中文')).toEqual({ ok: true, exists: true })
    expect(text('.config/opencode/AGENTS.md')).toBe('中文')
    // Emptying an existing file is a real edit.
    files.write('opencode', '')
    expect(text('.config/opencode/AGENTS.md')).toBe('')
  })

  it('writes through a symlink to its target, keeping the link and the mode', () => {
    put('dotfiles/claude.md', 'old')
    chmodSync(at('dotfiles/claude.md'), 0o600)
    mkdirSync(at('.claude'))
    symlinkSync('../dotfiles/claude.md', at('.claude/CLAUDE.md'))
    expect(files.read('claude').text).toBe('old')
    expect(files.write('claude', 'new')).toEqual({ ok: true, exists: true })
    expect(lstatSync(at('.claude/CLAUDE.md')).isSymbolicLink()).toBe(true)
    expect(text('dotfiles/claude.md')).toBe('new')
    expect(statSync(at('dotfiles/claude.md')).mode & 0o777).toBe(0o600)
  })

  it('creates the target of a link that points nowhere yet', () => {
    mkdirSync(at('.claude'))
    symlinkSync(at('dotfiles/claude.md'), at('.claude/CLAUDE.md'))
    expect(files.write('claude', 'new')).toEqual({ ok: true, exists: true })
    expect(text('dotfiles/claude.md')).toBe('new')
    expect(lstatSync(at('.claude/CLAUDE.md')).isSymbolicLink()).toBe(true)
  })

  it('reports a failed write and leaves a read-only file alone', () => {
    put('.claude/CLAUDE.md', 'old')
    chmodSync(at('.claude/CLAUDE.md'), 0o400)
    const log = vi.spyOn(console, 'error').mockImplementation(() => {})
    expect(files.write('claude', 'new')).toMatchObject({ ok: false })
    expect(text('.claude/CLAUDE.md')).toBe('old')
    log.mockRestore()
  })

  it('refuses to read what it could not write back unchanged', () => {
    mkdirSync(at('.claude'))
    writeFileSync(at('.claude/CLAUDE.md'), Buffer.from([0xff, 0xfe, 0x00]))
    expect(() => files.read('claude')).toThrow()
  })

  it('reports another writer’s content, not its own, also for a file not created yet', async () => {
    const changes: InstructionFileChange[] = []
    files.watch('claude', (change) => changes.push(change))
    files.read('claude')
    files.write('claude', 'mine')
    await new Promise((done) => setTimeout(done, 1200))
    expect(changes).toEqual([])
    put('.claude/CLAUDE.md', 'theirs')
    await vi.waitFor(() => expect(changes).toEqual([{ agent: 'claude', text: 'theirs', exists: true }]), { timeout: 5000 })
    rmSync(at('.claude/CLAUDE.md'))
    await vi.waitFor(() => expect(changes.at(-1)).toEqual({ agent: 'claude', text: '', exists: false }), { timeout: 5000 })
  })
})
