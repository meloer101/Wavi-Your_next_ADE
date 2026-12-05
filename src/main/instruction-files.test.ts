import { EventEmitter } from 'node:events'
import { chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { InstructionFileChange } from '@shared/instruction-files'
import { IPC } from '@shared/ipc'
import { createInstructionFiles, registerInstructionFileHandlers } from './instruction-files'

type Handler = (event: { sender: unknown }, ...args: unknown[]) => unknown
const ipc = vi.hoisted(() => new Map<string, unknown>())
vi.mock('electron', () => {
  const register = (channel: string, handler: unknown) => void ipc.set(channel, handler)
  return { ipcMain: { handle: register, on: register } }
})

/** A window as the handlers see it. */
class FakeSender extends EventEmitter {
  readonly sent: InstructionFileChange[] = []
  constructor(readonly id: number) {
    super()
  }
  send(_channel: string, change: InstructionFileChange): void {
    this.sent.push(change)
  }
  isDestroyed(): boolean {
    return false
  }
}
const call = (channel: string, sender: FakeSender, ...args: unknown[]): unknown => (ipc.get(channel) as Handler)({ sender }, ...args)
/** Longer than one poll of watchFile. */
const polled = () => new Promise((done) => setTimeout(done, 1200))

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
  files.unwatch(1)
  rmSync(home, { recursive: true, force: true })
})

describe('instruction files', () => {
  it('refuses anything but an agent that has a file', () => {
    for (const bad of ['nobody', 'cursor', 'shell', '../../etc/passwd', 1, null, undefined]) {
      expect(() => files.read(1, bad)).toThrow('unknown agent')
      expect(() => files.write(1, bad, 'x')).toThrow('unknown agent')
      expect(() => files.watch(1, bad, () => {})).toThrow('unknown agent')
    }
    expect(() => files.write(1, 'claude', 5)).toThrow('invalid text')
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
    expect(files.read(1, 'codex')).toEqual({ text: 'base', exists: true, path: '~/.codex/AGENTS.md' })
    put('.codex/AGENTS.override.md', 'override')
    // The label follows the file read, although the list was made before the override existed.
    expect(files.read(1, 'codex')).toEqual({ text: 'override', exists: true, path: '~/.codex/AGENTS.override.md' })
    expect(files.write(1, 'codex', 'new')).toEqual({ ok: true, exists: true })
    expect(text('.codex/AGENTS.override.md')).toBe('new')
    expect(text('.codex/AGENTS.md')).toBe('base')
  })

  it('writes to the file that was read, although an override appeared since', () => {
    put('.codex/AGENTS.md', 'base')
    files.read(1, 'codex')
    put('.codex/AGENTS.override.md', 'override')
    files.write(1, 'codex', 'edited')
    expect(text('.codex/AGENTS.md')).toBe('edited')
    expect(text('.codex/AGENTS.override.md')).toBe('override')
  })

  it('creates the parent directories, but not for an empty first write', () => {
    expect(files.read(1, 'opencode')).toEqual({ text: '', exists: false, path: '~/.config/opencode/AGENTS.md' })
    expect(files.write(1, 'opencode', '')).toEqual({ ok: true, exists: false })
    expect(existsSync(at('.config'))).toBe(false)
    expect(files.write(1, 'opencode', '中文')).toEqual({ ok: true, exists: true })
    expect(text('.config/opencode/AGENTS.md')).toBe('中文')
    // Emptying an existing file is a real edit.
    files.write(1, 'opencode', '')
    expect(text('.config/opencode/AGENTS.md')).toBe('')
  })

  it('writes through a symlink to its target, keeping the link and the mode', () => {
    put('dotfiles/claude.md', 'old')
    chmodSync(at('dotfiles/claude.md'), 0o600)
    mkdirSync(at('.claude'))
    symlinkSync('../dotfiles/claude.md', at('.claude/CLAUDE.md'))
    expect(files.read(1, 'claude').text).toBe('old')
    expect(files.write(1, 'claude', 'new')).toEqual({ ok: true, exists: true })
    expect(lstatSync(at('.claude/CLAUDE.md')).isSymbolicLink()).toBe(true)
    expect(text('dotfiles/claude.md')).toBe('new')
    expect(statSync(at('dotfiles/claude.md')).mode & 0o777).toBe(0o600)
  })

  it('creates the target of a link that points nowhere yet', () => {
    mkdirSync(at('.claude'))
    symlinkSync(at('dotfiles/claude.md'), at('.claude/CLAUDE.md'))
    expect(files.write(1, 'claude', 'new')).toEqual({ ok: true, exists: true })
    expect(text('dotfiles/claude.md')).toBe('new')
    expect(lstatSync(at('.claude/CLAUDE.md')).isSymbolicLink()).toBe(true)
  })

  it('never writes through a link left at the temporary name', () => {
    put('.claude/CLAUDE.md', 'old')
    chmodSync(at('.claude/CLAUDE.md'), 0o600)
    put('victim', 'untouched')
    symlinkSync(at('victim'), at('.claude/CLAUDE.md.wavi-tmp'))
    expect(files.write(1, 'claude', 'new')).toEqual({ ok: true, exists: true })
    expect(text('victim')).toBe('untouched')
    expect(text('.claude/CLAUDE.md')).toBe('new')
    expect(statSync(at('.claude/CLAUDE.md')).mode & 0o777).toBe(0o600)
    expect(existsSync(at('.claude/CLAUDE.md.wavi-tmp'))).toBe(false)
  })

  it('keeps a group-writable mode the umask would narrow', () => {
    put('.claude/CLAUDE.md', 'old')
    chmodSync(at('.claude/CLAUDE.md'), 0o664)
    expect(files.write(1, 'claude', 'new')).toEqual({ ok: true, exists: true })
    expect(statSync(at('.claude/CLAUDE.md')).mode & 0o777).toBe(0o664)
  })

  it('reports a failed write and leaves a read-only file alone', () => {
    put('.claude/CLAUDE.md', 'old')
    chmodSync(at('.claude/CLAUDE.md'), 0o400)
    const log = vi.spyOn(console, 'error').mockImplementation(() => {})
    expect(files.write(1, 'claude', 'new')).toMatchObject({ ok: false })
    expect(text('.claude/CLAUDE.md')).toBe('old')
    log.mockRestore()
  })

  it('refuses to read what it could not write back unchanged', () => {
    mkdirSync(at('.claude'))
    writeFileSync(at('.claude/CLAUDE.md'), Buffer.from([0xff, 0xfe, 0x00]))
    expect(() => files.read(1, 'claude')).toThrow()
  })

  it('reports another writer’s content, not its own, also for a file not created yet', async () => {
    const changes: InstructionFileChange[] = []
    files.watch(1, 'claude', (change) => changes.push(change))
    files.read(1, 'claude')
    files.write(1, 'claude', 'mine')
    await polled()
    expect(changes).toEqual([])
    put('.claude/CLAUDE.md', 'theirs')
    await vi.waitFor(() => expect(changes).toEqual([{ agent: 'claude', text: 'theirs', exists: true }]), { timeout: 5000 })
    rmSync(at('.claude/CLAUDE.md'))
    await vi.waitFor(() => expect(changes.at(-1)).toEqual({ agent: 'claude', text: '', exists: false }), { timeout: 5000 })
  })

  it('reports an empty file being created or deleted', async () => {
    const changes: InstructionFileChange[] = []
    files.watch(1, 'claude', (change) => changes.push(change))
    // A change undone within one poll goes unseen: let the watcher see each state first.
    await polled()
    put('.claude/CLAUDE.md', '')
    await vi.waitFor(() => expect(changes).toEqual([{ agent: 'claude', text: '', exists: true }]), { timeout: 5000 })
    await polled()
    rmSync(at('.claude/CLAUDE.md'))
    await vi.waitFor(() => expect(changes.at(-1)).toEqual({ agent: 'claude', text: '', exists: false }), { timeout: 5000 })
  })

  it('keeps one watch per window: unwatch, reload and close end only their own', async () => {
    registerInstructionFileHandlers(files)
    const first = new FakeSender(1)
    const second = new FakeSender(2)
    // Each change waits for the watcher's first stat: a file written before it would be taken as the starting content.
    const watchBoth = async () => {
      call(IPC.instructionsWatch, first, 'claude')
      call(IPC.instructionsWatch, second, 'claude')
      await polled()
    }
    await watchBoth()
    call(IPC.instructionsUnwatch, first)
    put('.claude/CLAUDE.md', 'one')
    await vi.waitFor(() => expect(second.sent).toHaveLength(1), { timeout: 15000 })
    expect(first.sent).toEqual([])

    // One window's write is news to the other.
    await watchBoth()
    call(IPC.instructionsWrite, first, 'claude', 'two')
    await vi.waitFor(() => expect(second.sent.at(-1)?.text).toBe('two'), { timeout: 15000 })
    expect(first.sent).toEqual([])

    // A same-document navigation is no reload.
    second.emit('did-start-navigation', { isMainFrame: true, isSameDocument: true })
    first.emit('did-start-navigation', { isMainFrame: true, isSameDocument: false })
    put('.claude/CLAUDE.md', 'three')
    await vi.waitFor(() => expect(second.sent.at(-1)?.text).toBe('three'), { timeout: 15000 })
    expect(first.sent).toEqual([])

    second.emit('destroyed')
    put('.claude/CLAUDE.md', 'four')
    await polled()
    expect(second.sent.at(-1)?.text).toBe('three')
    files.unwatch(2)
  })
})
