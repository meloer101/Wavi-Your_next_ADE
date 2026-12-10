// Inputs and outputs of permission-scope.ts `describeAllowAlways` (what "allow always" on a permission request would
// allow), for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until
// N5). `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/permission-scope.vectors.test.ts` writes the file after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TodoProgressTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { describeAllowAlways } from './permission-scope'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/permission-scope.json')

const rule = (toolName: unknown, ruleContent?: unknown): Record<string, unknown> =>
  ruleContent === undefined ? { toolName } : { toolName, ruleContent }

const CASES: unknown[][] = [
  [],
  [null, 3, 'x', []],
  [{ type: 'addRules', rules: [rule('Bash', 'pnpm prisma:*')], behavior: 'allow', destination: 'session' }],
  [{ type: 'addRules', rules: [rule(' Bash ', '  ')], destination: 'localSettings' }],
  [{ type: 'replaceRules', rules: [rule('Edit')], destination: 'projectSettings' }],
  [{ type: 'addRules', rules: [rule('Bash')], behavior: 'deny', destination: 'projectSettings' }],
  [{ type: 'addRules', rules: [rule('WebFetch', 'domain:example.com')], destination: 'cliArg' }],
  [{ type: 'addRules', rules: 'no', destination: 'projectSettings' }],
  [{ type: 'addRules', rules: [null, rule(''), rule(5), rule('x'.repeat(301))], destination: 'projectSettings' }],
  [{ type: 'addDirectories', directories: ['/a', '  ', 7, ' /b '], destination: 'session' }],
  [{ type: 'addDirectories', directories: ['/c'], destination: 'userSettings' }],
  [{ type: 'addDirectories', directories: [], destination: 'userSettings' }, { type: 'addRules', rules: [rule('Read')] }],
  [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }],
  [{ type: 'addRules', rules: Array.from({ length: 10 }, (_, i) => rule(`T${i}`)) },
    { type: 'addDirectories', directories: Array.from({ length: 9 }, (_, i) => `/d${i}`) }],
  [{ type: 'addRules', rules: [rule('Bash', 'y'.repeat(300))], destination: null }],
  [{ type: 'addRules', rules: [rule('Bash', 'y'.repeat(301))], destination: 'session' }]
]

describe('permission-scope vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/permission-scope.json is what the TS computes', () => {
    const now = JSON.stringify(CASES.map((suggestions) => ({ suggestions, out: describeAllowAlways(suggestions) })), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
