// What cli-adapters.ts computes for the agents on the adapter path (Gemini CLI, Qwen Code: a system defaults file named by
// a variable; Pi: its extension), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the
// behaviour reference until N5). Claude Code and Codex have their own adapters (settings.ts, codex-config.ts); OpenCode,
// Grok, Kiro and Crush report OSC 7501 and every other CLI only titles, so cli-adapters.ts has nothing for them.
// `cliAdapterLaunch` runs on a temporary folder (paths in the vectors are relative to it: `{dir}`).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/hooks/cli-adapters.vectors.test.ts` writes the file after a deliberate
// change. Replayed by mac/WaviPackage/Tests/WaviCoreTests/HookInfraTests.swift.
import { mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { adminDefaultsPath, buildCliDefaults, cliAdapterLaunch, defaultsFileName, defaultsVariable, piExtensionPath, readAdminDefaults, type SettingsCli } from './cli-adapters'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/cli-adapters.json')
const SCRIPT = '/Applications/Wavi.app/Contents/Resources/hooks/tr-hook.sh'
const CLIS: SettingsCli[] = ['gemini', 'qwen']

const ENVS: Record<string, string>[] = [
  {},
  { GEMINI_CLI_SYSTEM_DEFAULTS_PATH: '/etc/g/defaults.json', QWEN_CODE_SYSTEM_DEFAULTS_PATH: '/etc/q/defaults.json' },
  { GEMINI_CLI_SYSTEM_DEFAULTS_PATH: '', GEMINI_CLI_SYSTEM_SETTINGS_PATH: '/etc/g/settings.json', QWEN_CODE_SYSTEM_SETTINGS_PATH: '/etc/q/settings.json' },
  { GEMINI_CLI_SYSTEM_SETTINGS_PATH: 'relative.json', QWEN_CODE_SYSTEM_SETTINGS_PATH: 'a/b/' },
  { GEMINI_CLI_SYSTEM_SETTINGS_PATH: '/', QWEN_CODE_SYSTEM_SETTINGS_PATH: '/x//y/./z.json' },
  { GEMINI_CLI_SYSTEM_SETTINGS_PATH: '/x/../y/s.json', QWEN_CODE_SYSTEM_SETTINGS_PATH: '' }
]

/** Administrator files: whole-line `//` comments are dropped, anything else must be a JSON object. */
const ADMIN_TEXTS: (string | null)[] = [
  null,
  '',
  '{"a": 1}',
  '// admin\n  // more\n{"a": 1}\n',
  '\t// tab\r\n{"model": "x", "hooks": {"Stop": [{"matcher": "a", "hooks": []}], "Other": 1}, "z": 2}',
  '﻿// a BOM before the comment\n{"a": 1}',
  ' 　// odd spaces\n{"a": 1}',
  '{"url": "http://example.com/x"}',
  '{"a": 1} // trailing comment',
  '{"a": "x // cut after a line separator"}',
  '\n\n// after blank lines\n\n{"b": [1, 2]}',
  '[1, 2]',
  '"text"',
  'null',
  '{"hooks": []}',
  '{"hooks": {"SessionStart": "not an array", "BeforeTool": [{"x": 1}]}}',
  '{broken'
]

function adminCases() {
  return ADMIN_TEXTS.map((text) => ({
    text,
    out: readAdminDefaults('/admin.json', () => {
      if (text === null) throw new Error('ENOENT')
      return text
    })
  }))
}

function compute(base: string) {
  const adminPath = CLIS.flatMap((cli) => ENVS.map((env) => ({ cli, env, out: adminDefaultsPath(cli, env) })))
  const admin = adminCases()
  const defaults = CLIS.flatMap((cli) =>
    admin.map(({ out }) => ({ cli, admin: out, out: JSON.stringify(buildCliDefaults(cli, SCRIPT, out), null, 2) }))
  )
  const pi = ['/a/b/tr-hook.sh', 'tr-hook.sh', '/tr-hook.sh', '/a//b/./tr-hook.sh'].map((script) => ({ script, out: piExtensionPath(script) }))
  const names = CLIS.map((cli) => ({ cli, variable: defaultsVariable(cli), file: defaultsFileName(cli) }))
  const launches = (['gemini', 'qwen', 'pi'] as const).flatMap((agent) =>
    [null, '// admin\n{"model": "m", "hooks": {"SessionStart": [{"matcher": "x", "hooks": []}]}}'].map((adminText, i) => {
      const dir = join(base, `${agent}-${i}`, 'daemon')
      const adminFile = join(base, `${agent}-${i}-admin.json`)
      if (adminText !== null) writeFileSync(adminFile, adminText)
      const env = { GEMINI_CLI_SYSTEM_DEFAULTS_PATH: adminFile, QWEN_CODE_SYSTEM_DEFAULTS_PATH: adminFile }
      const launch = cliAdapterLaunch(agent, dir, SCRIPT, env)
      const rel = (value: string): string => value.split(base).join('{base}')
      const file = agent === 'pi' ? null : join(dir, defaultsFileName(agent))
      return {
        agent,
        adminText,
        env: launch ? Object.fromEntries(Object.entries(launch.env).map(([k, v]) => [k, rel(v)])) : null,
        args: launch?.args ?? null,
        file: file ? rel(file) : null,
        content: file ? readFileSync(file, 'utf8') : null,
        mode: file ? (statSync(file).mode & 0o777).toString(8) : null,
        dirMode: file ? (statSync(dir).mode & 0o777).toString(8) : null
      }
    })
  )
  return { script: SCRIPT, adminPath, admin, defaults, pi, names, launches }
}

describe('cli-adapters vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/cli-adapters.json is what the TS computes', () => {
    const base = realpathSync(mkdtempSync(join(tmpdir(), 'tr-cli-adapters-vectors-')))
    try {
      const now = JSON.stringify(compute(base), null, 2) + '\n'
      if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
      expect(readFileSync(FILE, 'utf8')).toBe(now)
    } finally {
      rmSync(base, { recursive: true, force: true })
    }
  })
})
