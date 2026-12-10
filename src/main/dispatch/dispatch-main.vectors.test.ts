// Inputs and outputs of src/main/dispatch's pure helpers (PRD F21) for the native app's Swift port to replay (PRD §6.21):
// the Claude inbox check, the per-session `wavi` token, Codex's config.toml `sandbox_mode` check and where that file
// is. `WAVI_WRITE_VECTORS=1 npx vitest run src/main/dispatch/dispatch-main.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/DispatchMainTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { withoutRepeatedCases } from '@shared/swift-vectors'
import { codexConfigPath, setsSandboxMode } from './leader'
import { parseInbox, waviTokenFor } from './requests'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-main.json')

const INBOXES: Array<[string, unknown]> = [
  ['ok', { socket: '/tmp/cc-socks/1.sock', token: 'abc.DEF_~+/=-9' }],
  ['relative socket', { socket: 'tmp/1.sock', token: 't' }],
  ['socket 1023', { socket: `/${'s'.repeat(1022)}`, token: 't' }],
  ['socket 1024', { socket: `/${'s'.repeat(1023)}`, token: 't' }],
  ['socket NUL', { socket: '/a\0b', token: 't' }],
  ['token empty', { socket: '/a', token: '' }],
  ['token 512', { socket: '/a', token: 't'.repeat(512) }],
  ['token 513', { socket: '/a', token: 't'.repeat(513) }],
  ['token space', { socket: '/a', token: 'a b' }],
  ['token not text', { socket: '/a', token: 5 }],
  ['extra keys dropped', { token: 'k', socket: '/z', other: 1 }],
  ['null', null],
  ['array', ['/a', 't']],
  ['CJK socket path', { socket: '/Users/m/开发/a.sock', token: 't' }]
]

// Codex config.toml files: the cases of leader.test.ts and the TOML a user's file holds.
const CONFIGS: Array<[string, string]> = [
  ['top level', 'sandbox_mode = "workspace-write"\nmodel = "gpt-5"\n'],
  ['chosen profile', 'profile = "fast"\n[profiles.fast]\nsandbox_mode = "danger-full-access"\n'],
  ['profile not chosen', 'model = "gpt-5"\n[profiles.fast]\nsandbox_mode = "danger-full-access"\n'],
  ['other profile chosen', 'profile = "slow"\n[profiles.fast]\nsandbox_mode = "danger-full-access"\n[profiles.slow]\nmodel = "o3"\n'],
  ['commented out', 'model = "gpt-5"\n# sandbox_mode = "read-only"\n'],
  ['empty', ''],
  ['does not parse, has the key', 'model = \nsandbox_mode = "workspace-write"\n'],
  ['does not parse, no key', 'model = \n'],
  ['does not parse, indented key', 'model = \n   sandbox_mode   = "x"\n'],
  ['does not parse, key after a CR', 'model = \rsandbox_mode = 1'],
  ['does not parse, key inside a comment line', 'model = \n# sandbox_mode = "x"\n'],
  ['sandbox_mode inside another table', '[sandbox_workspace_write]\nsandbox_mode = "x"\n'],
  ['dotted key at top', 'profiles.fast.sandbox_mode = "read-only"\nprofile = "fast"\n'],
  ['quoted keys', '"profile" = \'fast\'\n[profiles."fast"]\n"sandbox_mode" = "x"\n'],
  ['profile in single quotes', "profile = 'fast'\n[profiles.fast]\nsandbox_mode = 'x'\n"],
  ['profiles table then dotted', 'profile = "fast"\n[profiles]\nfast.sandbox_mode = "x"\n'],
  ['inline table profile', 'profile = "fast"\nprofiles = { fast = { sandbox_mode = "x" } }\n'],
  ['inline table other profile', 'profile = "fast"\nprofiles = { slow = { sandbox_mode = "x" } }\n'],
  ['profile not a string', 'profile = 3\n[profiles.3]\nsandbox_mode = "x"\n'],
  ['profile is a table name only', 'profile = "fast"\n[profiles.fast]\n'],
  ['typical config', 'model = "gpt-5.1-codex"\nmodel_reasoning_effort = "high"\napproval_policy = "on-request"\n\n[mcp_servers.figma]\ncommand = "npx"\nargs = ["-y", "figma-mcp", "--stdio"]\nenv = { "FIGMA_TOKEN" = "x" }\n\n[projects."/Users/m/code"]\ntrust_level = "trusted"\n'],
  ['typical config with sandbox', 'model = "gpt-5.1-codex"\nsandbox_mode = "workspace-write"\n\n[sandbox_workspace_write]\nnetwork_access = true\nwritable_roots = [\n  "/tmp",\n  "/Users/m/.cache", # caches\n]\n'],
  ['multi-line string', 'instructions = """\nBe brief.\nsandbox_mode = "x"\n"""\nmodel = "o3"\n'],
  ['multi-line literal', "notes = '''\nsandbox_mode = 1\n'''\n"],
  ['numbers, booleans and dates', 'a = 1\nb = -2.5e3\nc = true\nd = 1979-05-27T07:32:00Z\ne = 1979-05-27 07:32:00\nf = 0x1F\nsandbox_mode = "x"\n'],
  ['array of tables', '[[profiles]]\nname = "fast"\nsandbox_mode = "x"\nprofile = "fast"\n'],
  ['duplicate key', 'model = "a"\nmodel = "b"\n'],
  ['duplicate key with sandbox line', 'model = "a"\nmodel = "b"\n  sandbox_mode = "x"\n'],
  ['duplicate table', '[a]\nx = 1\n[a]\ny = 2\nsandbox_mode = 1\n'],
  ['CRLF line ends', 'profile = "fast"\r\n[profiles.fast]\r\nsandbox_mode = "x"\r\n'],
  ['comment after value', 'sandbox_mode = "x" # why\n'],
  ['two values on a line', 'a = 1 b = 2\nsandbox_mode = "x"\n'],
  ['unclosed string', 'a = "open\nsandbox_mode = "x"\n'],
  ['escapes in strings', 'a = "tab\\t quote\\" uni\\u00e9"\nprofile = "f\\u0061st"\n[profiles.fast]\nsandbox_mode = "x"\n'],
  ['key with spaces around dots', 'profile = "fast"\nprofiles . fast . sandbox_mode = "x"\n'],
  ['empty inline table', 'a = {}\nb = []\n'],
  ['header with comment', 'profile = "p"\n[profiles.p] # mine\nsandbox_mode = "x"\n'],
  ['sandbox_mode is a table', '[sandbox_mode]\nx = 1\n'],
  ['nested arrays', 'a = [[1, 2], ["x", "y"], [{ k = 1 }]]\nsandbox_mode = "x"\n']
]

const CONFIG_PATHS: Array<[Record<string, string>, string]> = [
  [{ CODEX_HOME: '/opt/codex' }, '/Users/me'],
  [{ CODEX_HOME: 'relative' }, '/Users/me'],
  [{}, '/Users/me'],
  [{ CODEX_HOME: '' }, '/Users/me'],
  [{ CODEX_HOME: '/opt/codex/' }, '/Users/me'],
  [{ CODEX_HOME: '/opt/./x/../codex//' }, '/Users/me'],
  [{ CODEX_HOME: '/' }, '/Users/me'],
  [{ CODEX_HOME: '/..' }, '/Users/me'],
  [{}, '/Users/me/']
]

const TOKENS: Array<[string, string]> = [
  ['f'.repeat(64), 's-abc'],
  ['0'.repeat(64), 's-1'],
  ['secret', '会话']
]

function compute() {
  return withoutRepeatedCases({
    note: 'Generated by src/main/dispatch/dispatch-main.vectors.test.ts from src/main/dispatch/{requests,leader}.ts. Inputs are JSON text.',
    parseInbox: INBOXES.map(([name, raw]) => {
      const inbox = parseInbox(raw)
      return { name, input: JSON.stringify(raw), out: inbox ? JSON.stringify(inbox) : null }
    }),
    setsSandboxMode: CONFIGS.map(([name, toml]) => ({ name, toml, out: setsSandboxMode(toml) })),
    codexConfigPath: CONFIG_PATHS.map(([env, home]) => ({ env, home, out: codexConfigPath(env, home) })),
    waviToken: TOKENS.map(([secret, sessionId]) => ({ secret, sessionId, out: waviTokenFor(secret, sessionId) }))
  })
}

describe('dispatch main vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/dispatch-main.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
