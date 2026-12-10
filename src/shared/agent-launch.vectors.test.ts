// Inputs and outputs of agent-launch.ts and agents.ts for the native app's Swift port to replay (PRD §6.21: the TS
// implementation is the behaviour reference until N5): every agent's row, its permission levels, and the argv / login
// shell arguments for each launch option. This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/agent-launch.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/AgentLaunchTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  agentArgv,
  agentShellArgs,
  childPermission,
  CLI_PERMISSIONS,
  cliPermissionHasDefault,
  cliPermissionLevels,
  cliPlainPermission,
  CONTINUE_LATEST,
  dispatcherPermission,
  isLaunchEffort,
  isLaunchModel,
  parseAgentMarker,
  promptOnCommandLine,
  shellQuote,
  tomlString,
  type AgentLaunchOptions
} from './agent-launch'
import { AGENT_SPECS, CLI_AGENTS, cliBinary, cliInstall, hasHooks, hasOwnAdapter, headlessAgent, shortAgentName, usageVendor } from './agents'
import { GUI_PERMISSIONS } from './gui-chat'
import { guiPermissionLevels } from './gui-agents'
import type { AgentKind, SessionUi } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-launch.json')

const CWD = "/Users/me/dev/it's \"here\"\\x"
const PI_GATE = '/Applications/Wavi.app/Contents/Resources/hooks/wavi-pi-gate.js'

// [name, options]: run for every agent. Each option alone, the ones that interact (resume drops the prompt, effort and
// the permission; a leader's own mode wins), and the values a command line must refuse.
const OPTIONS: Array<[string, AgentLaunchOptions]> = [
  ['nothing', {}],
  ['a first prompt', { initialPrompt: 'Fix the "login" bug\nand it\'s tests' }],
  ['a blank first prompt', { initialPrompt: ' \n\t ' }],
  ['a prompt with surrounding space is passed as written', { initialPrompt: '  hi  ' }],
  ['a prompt that looks like a flag', { initialPrompt: '--help' }],
  ['resume by id with a prompt, effort and permission', { resumeAgentSessionId: '0d9f-11aa', initialPrompt: 'continue', effort: 'high', permission: 'full-access', addDir: '/tmp/att' }],
  ['continue the latest', { resumeAgentSessionId: CONTINUE_LATEST, initialPrompt: 'again' }],
  ['an unsafe resume id is ignored', { resumeAgentSessionId: '-rf /', initialPrompt: 'hi' }],
  ['a model and an effort', { model: 'claude-opus-5-5[1m]', effort: 'xhigh' }],
  ['an unsafe model and effort are dropped', { model: '-m x', effort: 'High' }],
  ['an effort the CLI does not list is still passed', { effort: 'turbo-2' }],
  ['hooks: Claude settings and Codex config', { claudeSettingsPath: '/tmp/hooks/claude-settings.json', codexConfig: ['hooks.Stop=[{x=1}]', 'hooks.state={a="b"}'] }],
  ['empty Claude settings path and add-dir', { claudeSettingsPath: '', addDir: '' }],
  ['an attachment folder', { addDir: '/tmp/task attachments', initialPrompt: 'look' }],
  ['extra arguments', { extraArgs: ['-e', '/ext/pi.js', '--append-system-prompt', 'be brief'] }],
  ['a leader\'s own Claude mode wins over the permission', { extraArgs: ['--permission-mode', 'auto', '--disallowedTools', 'Edit'], permission: 'ask' }],
  ['a leader\'s own Codex profile wins over the permission', { extraArgs: ['-c', 'default_permissions="wavi-leader"'], permission: 'full-access' }],
  ...GUI_PERMISSIONS.map((permission): [string, AgentLaunchOptions] => [`permission ${permission}`, { permission, piGatePath: PI_GATE, initialPrompt: 'go' }]),
  ['permission ask without the Pi gate', { permission: 'ask' }],
  ['permission accept-edits with an empty Pi gate path', { permission: 'accept-edits', piGatePath: '' }]
]

// [name, kind, shell, options]: the login shell wrapper, per shell family.
const SHELLS: Array<[string, AgentKind, string, AgentLaunchOptions]> = [
  ['zsh, nothing', 'claude', '/bin/zsh', {}],
  ['bash with PATH prefix and setup', 'codex', '/bin/bash', { pathPrefix: "/Users/me/Library/Application Support/Wavi/bin's", before: 'npm ci && echo "ok"', initialPrompt: 'hi' }],
  ['fish with PATH prefix and setup', 'claude', '/opt/homebrew/bin/fish', { pathPrefix: '/w/bin', before: 'make setup' }],
  ['fish by bare name', 'grok', 'fish', { initialPrompt: 'x' }],
  ['a shell named like fish is not fish', 'grok', '/usr/local/bin/catfish', {}],
  ['a shell with a quote in its path', 'claude', "/Users/o'brien/bin/zsh", {}],
  ['a plain shell', 'shell', '/bin/zsh', {}],
  ['a plain shell with setup and PATH prefix (the prefix is not used)', 'shell', '/bin/zsh', { before: 'source .envrc', pathPrefix: '/w/bin' }],
  ['a plain fish shell with setup', 'shell', '/usr/local/bin/fish', { before: 'echo hi' }],
  ['Goose permission variables', 'goose', '/bin/zsh', { permission: 'auto' }],
  ['Pi permission variables and gate', 'pi', '/bin/zsh', { permission: 'accept-edits', piGatePath: PI_GATE, initialPrompt: 'go' }],
  ['Pi permission variables on fish', 'pi', '/usr/local/bin/fish', { permission: 'ask', piGatePath: PI_GATE }],
  ['Pi without its gate', 'pi', '/bin/zsh', { permission: 'ask' }],
  ['Pi resuming ignores the permission', 'pi', '/bin/zsh', { permission: 'ask', resumeAgentSessionId: 'abc' }],
  ['the DeepSeek Harness TUI binary', 'dsh', '/bin/bash', { initialPrompt: 'hi' }],
  ['Kiro base arguments', 'kiro', '/bin/zsh', { resumeAgentSessionId: CONTINUE_LATEST }]
]

type Outcome = { out: string[] } | { error: string }
function attempt(run: () => string[]): Outcome {
  try {
    return { out: run() }
  } catch (error) {
    return { error: (error as Error).message }
  }
}

const UIS: SessionUi[] = ['cli', 'gui']

function compute() {
  return {
    note: 'Generated by src/shared/agent-launch.vectors.test.ts from src/shared/agent-launch.ts and agents.ts.',
    cwd: CWD,
    continueLatest: CONTINUE_LATEST,
    agents: CLI_AGENTS.map((id) => ({
      id,
      spec: AGENT_SPECS[id],
      cliBinary: cliBinary(id),
      cliInstall: cliInstall(id),
      promptOnCommandLine: promptOnCommandLine(id),
      permissions: Object.fromEntries(GUI_PERMISSIONS.filter((level) => CLI_PERMISSIONS[id][level] !== undefined).map((level) => [level, CLI_PERMISSIONS[id][level]])),
      cliPermissionLevels: cliPermissionLevels(id),
      cliPlainPermission: cliPlainPermission(id) ?? null,
      cliPermissionHasDefault: cliPermissionHasDefault(id),
      guiPermissionLevels: guiPermissionLevels(id),
      hasHooks: hasHooks(id),
      hasOwnAdapter: hasOwnAdapter(id),
      headless: headlessAgent(id) !== null,
      usageVendor: usageVendor(id) !== null,
      shortName: shortAgentName(id),
      childPermission: Object.fromEntries(UIS.map((ui) => [ui, GUI_PERMISSIONS.map((level) => childPermission(level, id, ui) ?? null)]))
    })),
    argv: CLI_AGENTS.flatMap((kind) => OPTIONS.map(([name, options]) => ({ name, kind, options, ...attempt(() => agentArgv(kind, CWD, options)) }))),
    shellArgs: SHELLS.map(([name, kind, shell, options]) => ({ name, kind, shell, options, ...attempt(() => agentShellArgs(kind, CWD, shell, options)) })),
    shellQuote: ['', 'plain', "it's", "''", 'a b', '$HOME', '中文 😀', 'back\\slash', "a'\u0301b", "end'"].map((input) => ({ input, out: shellQuote(input) })),
    tomlString: ['', '/a/b', 'say "hi"', 'back\\slash', '中文', 'q"\u0301', 'b\\\u0301', 'end"'].map((input) => ({ input, out: tomlString(input) })),
    marker: ['missing', 'exit;0', 'exit;1', 'exit;-1', 'exit;255', 'exit;-999', 'exit;1000', 'exit;', 'exit;1a', 'exit;-0', 'exit;01', 'exit; 1', 'Missing', '', 'exit;１'].map((input) => ({ input, out: parseAgentMarker(input) })),
    launchModel: ['opus', 'claude-opus-5-5[1m]', 'a/b:c@d.e_f', '-x', '', 'a b', 'm'.repeat(80), 'm'.repeat(81), 'é'].map((input) => ({ input, out: isLaunchModel(input) })),
    launchEffort: ['high', 'x-high2', 'High', '1x', '', 'e'.repeat(32), 'e'.repeat(33), 'a_b'].map((input) => ({ input, out: isLaunchEffort(input) })),
    dispatcherPermission: [
      { kind: 'claude', ui: 'gui', guiPermission: 'auto' },
      { kind: 'claude', ui: 'gui', guiPermission: 'auto', guiPlan: true },
      { kind: 'codex', ui: 'gui' },
      { kind: 'claude', ui: 'cli', reported: 'plan', leaderLevel: 'auto' },
      { kind: 'claude', ui: 'cli', reported: 'acceptEdits' },
      { kind: 'claude', ui: 'cli', reported: 'bypassPermissions' },
      { kind: 'claude', ui: 'cli', reported: 'dontAsk' },
      { kind: 'claude', ui: 'cli', reported: 'auto' },
      { kind: 'claude', ui: 'cli', leaderLevel: 'auto' },
      { kind: 'codex', ui: 'cli', reported: 'plan', leaderLevel: 'full-access' },
      { kind: 'shell', ui: 'cli' }
    ].map((input) => ({ input, out: dispatcherPermission(input as Parameters<typeof dispatcherPermission>[0]) ?? null }))
  }
}

describe('agent-launch vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/agent-launch.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
