import { describe, expect, it } from 'vitest'
import { exitReason, guiArgv, guiCommand, guiEnv, isImagePath, withPaths } from './launch'

describe('DeepSeek Harness GUI launch', () => {
  it('runs `dsh --profile acp`, with its level as DSH_PERMISSION_MODE (no level: 询问 = read-only)', () => {
    expect(guiArgv({ agent: 'dsh', realCwd: '/r', launch: {} })).toEqual(['dsh', '--profile', 'acp'])
    expect(guiArgv({ agent: 'dsh', realCwd: '/r', launch: { permission: 'full-access' } })).toEqual(['dsh', '--profile', 'acp'])
    expect(guiEnv('dsh')).toEqual({ DSH_PERMISSION_MODE: 'read-only' })
    expect(guiEnv('dsh', 'ask')).toEqual({ DSH_PERMISSION_MODE: 'read-only' })
    expect(guiEnv('dsh', 'accept-edits')).toEqual({ DSH_PERMISSION_MODE: 'workspace-write' })
    expect(guiEnv('dsh', 'full-access')).toEqual({ DSH_PERMISSION_MODE: 'danger-full-access' })
    // A level dsh does not have sets nothing; another agent's env is untouched.
    expect(guiEnv('dsh', 'auto')).toEqual({})
    expect(guiEnv('grok', 'full-access')).toEqual({})
  })
})

describe('guiArgv', () => {
  it('Claude: the stream-json flags, resume, the hooks file, the system prompt and the model', () => {
    const argv = guiArgv({ agent: 'claude', realCwd: '/r', launch: { model: 'opus' }, resume: 'abc-1', claudeSettingsPath: '/h/settings.json', extraArgs: ['--append-system-prompt', 'x'] })
    expect(argv).toEqual([
      'claude', '-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
      '--replay-user-messages', '--permission-prompt-tool', 'stdio', '--allow-dangerously-skip-permissions', '--resume', 'abc-1', '--settings', '/h/settings.json',
      '--append-system-prompt', 'x', '--model', 'opus'
    ])
  })

  it('Claude: a saved 权限 or 计划 as --permission-mode; 询问 is its default and passes none (Figma 56)', () => {
    const mode = (launch: { permission?: 'ask' | 'accept-edits' | 'auto' | 'full-access'; plan?: boolean }) => {
      const argv = guiArgv({ agent: 'claude', realCwd: '/r', launch })!
      const at = argv.indexOf('--permission-mode')
      return at < 0 ? null : argv[at + 1]
    }
    expect(mode({})).toBeNull()
    expect(mode({ permission: 'ask' })).toBeNull()
    expect(mode({ permission: 'accept-edits' })).toBe('acceptEdits')
    expect(mode({ permission: 'auto' })).toBe('auto')
    expect(mode({ permission: 'full-access' })).toBe('bypassPermissions')
    expect(mode({ permission: 'auto', plan: true })).toBe('plan')
  })

  it('Claude: asks for thinking summaries from 2.1.94 on, the first version with --thinking-display', () => {
    const display = (claudeVersion?: string | null) => {
      const argv = guiArgv({ agent: 'claude', realCwd: '/r', launch: {}, ...(claudeVersion !== undefined ? { claudeVersion } : {}) })!
      const at = argv.indexOf('--thinking-display')
      return at < 0 ? null : argv[at + 1]
    }
    expect(display('2.1.318')).toBe('summarized')
    expect(display('2.1.94')).toBe('summarized')
    expect(display('2.1.92')).toBeNull()
    expect(display(null)).toBeNull()
    expect(display()).toBeNull()
    expect(guiArgv({ agent: 'codex', realCwd: '/r', launch: {}, claudeVersion: '2.1.318' })).not.toContain('--thinking-display')
  })

  it('Claude: an unsafe resume id or model is left out', () => {
    const argv = guiArgv({ agent: 'claude', realCwd: '/r', launch: { model: '--danger' }, resume: '../x' })!
    expect(argv).not.toContain('--resume')
    expect(argv).not.toContain('--model')
  })

  it('Codex: global -c overrides (no update check, this folder trusted) before app-server', () => {
    expect(guiArgv({ agent: 'codex', realCwd: '/r/a"b', launch: {}, extraArgs: ['-c', 'developer_instructions="x"'] })).toEqual([
      'codex', '-c', 'check_for_update_on_startup=false', '-c', 'projects={"/r/a\\"b"={trust_level="trusted"}}', '-c', 'developer_instructions="x"', 'app-server'
    ])
  })

  it('ACP: the agent binary in ACP mode, or its adapter', () => {
    // Grok's permission mode is a launch argument (Figma 56): 询问 / 接受编辑 → default, 自动 → auto, 计划 → plan.
    expect(guiArgv({ agent: 'grok', realCwd: '/r', launch: {} })).toEqual(['grok', '--permission-mode', 'default', 'agent', 'stdio'])
    expect(guiArgv({ agent: 'grok', realCwd: '/r', launch: { permission: 'accept-edits' } })).toEqual(['grok', '--permission-mode', 'default', 'agent', 'stdio'])
    expect(guiArgv({ agent: 'grok', realCwd: '/r', launch: { permission: 'auto' } })).toEqual(['grok', '--permission-mode', 'auto', 'agent', 'stdio'])
    expect(guiArgv({ agent: 'grok', realCwd: '/r', launch: { permission: 'auto', plan: true } })).toEqual(['grok', '--permission-mode', 'plan', 'agent', 'stdio'])
    expect(guiArgv({ agent: 'gemini', realCwd: '/r', launch: { permission: 'auto' } })).toEqual(['gemini', '--acp'])
    expect(guiArgv({ agent: 'amp', realCwd: '/r', launch: {} })).toEqual(['amp-acp'])
    expect(guiArgv({ agent: 'crush', realCwd: '/r', launch: {} })).toBeNull()
    expect(guiEnv('droid')).toMatchObject({ DROID_DISABLE_AUTO_UPDATE: 'true' })
  })

  it('asks Claude for TodoWrite, which current models lack by default (Figma 59J task list)', () => {
    expect(guiEnv('claude')).toMatchObject({ CLAUDE_CODE_ENABLE_TODO_TOOLS: '1', CLAUDE_CODE_ENABLE_TASKS: '0' })
    expect(guiEnv('codex')).not.toHaveProperty('CLAUDE_CODE_ENABLE_TODO_TOOLS')
  })
})

describe('guiArgv · Pi (PRD F23 v1.160)', () => {
  it('rpc mode with model, thinking and conversation as launch arguments (set_model would write ~/.pi), and Wavi’s permission extension', () => {
    expect(
      guiArgv({ agent: 'pi', realCwd: '/r', launch: { model: 'deepseek/deepseek-v4-pro', effort: 'max' }, resume: 'f28af68b-1686-4294-b931-7230490b6222', piExtensionPath: '/res/hooks/wavi-pi-gui.js', extraArgs: ['--append-system-prompt', 'x'] })
    ).toEqual(['pi', '--mode', 'rpc', '--model', 'deepseek/deepseek-v4-pro', '--thinking', 'max', '--session-id', 'f28af68b-1686-4294-b931-7230490b6222', '-e', '/res/hooks/wavi-pi-gui.js', '--append-system-prompt', 'x'])
  })

  it('leaves out what is unknown or unsafe', () => {
    expect(guiArgv({ agent: 'pi', realCwd: '/r', launch: { model: '-x', effort: 'turbo' }, resume: '../a' })).toEqual(['pi', '--mode', 'rpc'])
  })
})

describe('guiCommand', () => {
  it('runs the binary directly, or through sh with the PATH prefix first', () => {
    expect(guiCommand(['claude', '-p'])).toEqual({ command: 'claude', args: ['-p'] })
    expect(guiCommand(['claude', "it's"], '/u/bin')).toEqual({ command: '/bin/sh', args: ['-c', `PATH='/u/bin':"$PATH"; export PATH; exec 'claude' 'it'\\''s'`] })
  })
})

describe('attachments and exits', () => {
  it('tells images from other files and appends paths', () => {
    expect(isImagePath('/a/b.PNG')).toBe(true)
    expect(isImagePath('/a/b.heic')).toBe(false)
    expect(withPaths('look', ['/a.txt', '/b.md'])).toBe('look\n\n/a.txt\n/b.md')
    expect(withPaths('', ['/a.txt'])).toBe('/a.txt')
    expect(withPaths('x', [])).toBe('x')
  })

  it('says why the process ended', () => {
    expect(exitReason({ exitCode: 127, stderr: 'zsh: command not found: grok' }, 'grok')).toBe('找不到 grok')
    expect(exitReason({ exitCode: 1, stderr: 'warn\nError: not logged in\n' }, 'codex')).toBe('codex 退出了（退出码 1）：warn Error: not logged in')
    expect(exitReason({ exitCode: 0, signal: 15, stderr: '' }, 'claude')).toBe('claude 被结束了')
  })
})
