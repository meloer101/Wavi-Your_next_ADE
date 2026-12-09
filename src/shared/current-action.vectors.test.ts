// Inputs and outputs of current-action.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation
// is the behaviour reference until N5). This test recomputes them with the TS functions in both languages, so the file
// cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/current-action.vectors.test.ts` writes it after a
// deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/CurrentActionTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { basename, currentAction } from './current-action'
import { setLang, type Lang } from './i18n'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/current-action.json')

const BASENAME: string[] = ['/repo/src/a.ts', '/a/b/', 'C:\\a\\b.txt', 'x.ts', 'a//b', 'a\\/b', '/', '', '//', 'dir/文件 名.md', ' spaced /x ']

// [name, tool, input]: every branch of current-action.test.ts, plus the cases its rules imply (blank strings, the
// fallbacks between keys, the 40 / 60 UTF-16 unit cuts, JavaScript's whitespace set, the URL parser's host).
const ACTIONS: Array<[string, string, Record<string, unknown>]> = [
  ['Read uses the basename', 'Read', { file_path: '/repo/src/a.ts' }],
  ['Read of a directory with a trailing slash', 'Read', { file_path: '/repo/src/' }],
  ['Read of the root', 'Read', { file_path: '/' }],
  ['Read with a blank path', 'Read', { file_path: '   ' }],
  ['Read with an empty path', 'Read', { file_path: '' }],
  ['Read with a non-string path', 'Read', { file_path: ['a'] }],
  ['Read ignores notebook_path', 'Read', { notebook_path: '/x/n.ipynb' }],
  ['known tool without usable input', 'Read', {}],
  ['Read keeps a format specifier in the name', 'Read', { file_path: '/x/%@ 100%.txt' }],
  ['Edit', 'Edit', { file_path: '/repo/src/auth/session.ts' }],
  ['Write', 'Write', { file_path: 'b.md', content: 'x' }],
  ['MultiEdit', 'MultiEdit', { file_path: '/x/c.tsx', edits: [] }],
  ['NotebookEdit', 'NotebookEdit', { notebook_path: '/x/n.ipynb' }],
  ['Edit prefers file_path over notebook_path', 'Edit', { file_path: '/a/f.ts', notebook_path: '/a/n.ipynb' }],
  ['Edit falls back to notebook_path when file_path is blank', 'NotebookEdit', { file_path: ' ', notebook_path: '/a/n.ipynb' }],
  ['Edit without a path', 'Write', { content: 'x' }],
  ['Edit with a Windows path', 'Edit', { file_path: 'C:\\repo\\main.rs' }],
  ['Bash short', 'Bash', { command: 'pnpm test' }],
  ['Bash collapses whitespace', 'Bash', { command: 'git\n  status' }],
  ['Bash trims', 'Bash', { command: '\t  ls -la  \r\n' }],
  ['Bash exactly 40 units', 'Bash', { command: 'b'.repeat(40) }],
  ['Bash 41 units', 'Bash', { command: 'c'.repeat(41) }],
  ['Bash 100 units', 'Bash', { command: 'a'.repeat(100) }],
  ['Bash counts after collapsing', 'Bash', { command: `${'d'.repeat(20)}     \n\n   ${'e'.repeat(19)}` }],
  ['Bash CJK counts one unit each', 'Bash', { command: '运行'.repeat(25) }],
  ['Bash emoji count two units each', 'Bash', { command: `${'😀'.repeat(20)}tail` }],
  ['Bash JavaScript whitespace (NBSP, ideographic space, BOM, line separator)', 'Bash', { command: 'a\u00a0b\u3000c\ufeffd\u2028e\u2003f' }],
  ['Bash non-whitespace lookalikes stay (NEL, zero-width space)', 'Bash', { command: 'a\u0085b\u200bc' }],
  ['Bash with a percent sign', 'Bash', { command: 'printf "100%s" %@' }],
  ['Bash blank command', 'Bash', { command: ' \n\t ' }],
  ['non-string input is ignored', 'Bash', { command: 42 }],
  ['Grep', 'Grep', { pattern: 'useSession', path: 'src' }],
  ['Glob', 'Glob', { pattern: '**/*.ts' }],
  ['Grep pattern exactly 60 units', 'Grep', { pattern: 'p'.repeat(60) }],
  ['Grep pattern 61 units', 'Grep', { pattern: 'q'.repeat(61) }],
  ['Grep multi-line pattern', 'Grep', { pattern: 'foo\\s+\n bar' }],
  ['Grep without pattern', 'Grep', { path: 'src' }],
  ['WebSearch', 'WebSearch', { query: 'electron notification' }],
  ['WebSearch long query', 'WebSearch', { query: 'how do I '.repeat(10) }],
  ['WebSearch without query', 'WebSearch', { pattern: 'x' }],
  ['WebFetch host', 'WebFetch', { url: 'https://docs.example.com/a/b?q=1' }],
  ['WebFetch invalid url', 'WebFetch', { url: 'not a url' }],
  ['WebFetch keeps a port', 'WebFetch', { url: 'http://localhost:3000/api' }],
  ['WebFetch drops the default port', 'WebFetch', { url: 'https://a.com:443/x' }],
  ['WebFetch drops the http default port', 'WebFetch', { url: 'http://a.com:80' }],
  ['WebFetch lowercases the host', 'WebFetch', { url: 'HTTPS://Docs.Example.COM/Path' }],
  ['WebFetch drops user info', 'WebFetch', { url: 'https://user:pass@host.dev/x' }],
  ['WebFetch IPv6', 'WebFetch', { url: 'http://[::1]:8080/' }],
  ['WebFetch IPv4', 'WebFetch', { url: 'http://127.0.0.1:5173' }],
  ['WebFetch IPv6 is written in its short form', 'WebFetch', { url: 'http://[0:0:0:0:0:0:0:1]/' }],
  ['WebFetch IPv6 lowercases and drops the default port', 'WebFetch', { url: 'http://[2001:DB8::0:1]:80/' }],
  ['WebFetch IPv6 with an IPv4 tail', 'WebFetch', { url: 'http://[::ffff:192.168.0.1]/' }],
  ['WebFetch IPv6 without the closing bracket', 'WebFetch', { url: 'http://[::1/' }],
  ['WebFetch IPv4 in hex and short form', 'WebFetch', { url: 'http://0x7f.1/' }],
  ['WebFetch IPv4 with a leading zero is octal', 'WebFetch', { url: 'http://010.0.0.1/' }],
  ['WebFetch IPv4 part out of range', 'WebFetch', { url: 'http://1.2.3.256/' }],
  ['WebFetch host ending in a number', 'WebFetch', { url: 'http://example.123/' }],
  ['WebFetch internationalized host', 'WebFetch', { url: 'https://例子.com/x' }],
  ['WebFetch internationalized host with capitals', 'WebFetch', { url: 'https://Bücher.DE/' }],
  ['WebFetch percent-encoded host', 'WebFetch', { url: 'https://ex%61mple.com/' }],
  ['WebFetch special scheme without slashes', 'WebFetch', { url: 'https:example.org/x' }],
  ['WebFetch backslashes act as slashes', 'WebFetch', { url: 'https:\\\\back.example\\x' }],
  ['WebFetch file URL with a host', 'WebFetch', { url: 'file://server/share/a.txt' }],
  ['WebFetch empty port', 'WebFetch', { url: 'https://a.com:/x' }],
  ['WebFetch non-special host keeps non-ASCII encoded', 'WebFetch', { url: 'git://例子.com/x' }],
  ['WebFetch host ends at a query', 'WebFetch', { url: 'https://example.com?x=1' }],
  ['WebFetch host ends at a fragment', 'WebFetch', { url: 'https://example.com#top' }],
  ['WebFetch trims spaces around the URL', 'WebFetch', { url: '  https://trim.example/  ' }],
  ['WebFetch without a scheme', 'WebFetch', { url: 'example.com/path' }],
  ['WebFetch file URL has no host', 'WebFetch', { url: 'file:///Users/me/a.html' }],
  ['WebFetch mailto has no host', 'WebFetch', { url: 'mailto:a@b.c' }],
  ['WebFetch special scheme without host', 'WebFetch', { url: 'https://' }],
  ['WebFetch space in host', 'WebFetch', { url: 'https://a b.com/' }],
  ['WebFetch bad port', 'WebFetch', { url: 'https://a.com:99999/' }],
  ['WebFetch non-special scheme with host', 'WebFetch', { url: 'git://Git.Example.org:9418/repo' }],
  ['WebFetch without url', 'WebFetch', {}],
  ['Task', 'Task', { description: '梳理鉴权流程', prompt: 'long' }],
  ['Agent alias', 'Agent', { description: 'explore' }],
  ['Task falls back to the prompt', 'Task', { prompt: 'Find every caller of\n  useSession' }],
  ['Task with a blank description uses the prompt', 'Agent', { description: '  ', prompt: 'p' }],
  ['Task description truncated at 60 units', 'Task', { description: '子'.repeat(70) }],
  ['Task without either', 'Task', {}],
  ['AskUserQuestion', 'AskUserQuestion', { questions: [{ question: '用哪个库？' }] }],
  ['AskUserQuestion uses the first question', 'AskUserQuestion', { questions: [{ question: 'first' }, { question: 'second' }] }],
  ['AskUserQuestion without questions', 'AskUserQuestion', {}],
  ['AskUserQuestion with an empty list', 'AskUserQuestion', { questions: [] }],
  ['AskUserQuestion with questions not a list', 'AskUserQuestion', { questions: { question: 'x' } }],
  ['AskUserQuestion with a null first item', 'AskUserQuestion', { questions: [null] }],
  ['AskUserQuestion with a string first item', 'AskUserQuestion', { questions: ['x'] }],
  ['AskUserQuestion with a non-string question', 'AskUserQuestion', { questions: [{ question: 7 }] }],
  ['AskUserQuestion with an empty question', 'AskUserQuestion', { questions: [{ question: '' }] }],
  ['AskUserQuestion with a blank question', 'AskUserQuestion', { questions: [{ question: '  \n ' }] }],
  ['AskUserQuestion with a long question', 'AskUserQuestion', { questions: [{ question: 'Which of these should we keep? '.repeat(3) }] }],
  ['ExitPlanMode', 'ExitPlanMode', { plan: '1. do it' }],
  ['ExitPlanMode without input', 'ExitPlanMode', {}],
  ['unknown tool', 'mcp__figma__get_screenshot', { nodeId: '1:2' }],
  ['tool names are case-sensitive', 'read', { file_path: '/a/b.ts' }],
  ['empty tool name', '', { file_path: '/a/b.ts' }]
]

function inLang<T>(lang: Lang, run: () => T): T {
  setLang(lang)
  return run()
}

function compute() {
  return {
    note: 'Generated by src/shared/current-action.vectors.test.ts from src/shared/current-action.ts. Lengths are UTF-16 units, as in JavaScript.',
    basename: BASENAME.map((path) => ({ path, out: basename(path) })),
    currentAction: ACTIONS.map(([name, tool, input]) => ({
      name,
      tool,
      input,
      zh: inLang('zh', () => currentAction(tool, input)),
      en: inLang('en', () => currentAction(tool, input))
    }))
  }
}

describe('current-action vectors', () => {
  afterEach(() => setLang('zh'))

  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/current-action.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
