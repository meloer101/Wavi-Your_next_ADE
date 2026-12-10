// Inputs and outputs of smol-toml's `parse` (what parseRepoSettings in repo-scripts.ts reads `.tr/settings.toml` with)
// for the native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// This test recomputes them, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/toml.vectors.test.ts`
// writes it after a deliberate change. Replayed by mac/WaviPackage/Tests/WaviKitTests/TomlTests.swift.
//
// Values are written with tags JSON has no room for: a table is `{ table: [[key, value], …] }` (keeping the JS key
// order), a date `{ date: toISOString(), kind }`, a number JSON cannot hold (NaN, ±Infinity, -0) `{ number: '…' }`.
// A case where the Swift port differs on purpose has `swift`, the result Swift gives (see the header of Toml.swift).
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { parse, TomlDate, TomlError } from 'smol-toml'
import { packRuns } from './swift-vectors'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/toml.json')

function tag(value: unknown): unknown {
  if (value instanceof TomlDate) {
    const kind = value.isDate() ? 'local-date' : value.isTime() ? 'local-time' : value.isLocal() ? 'local-datetime' : 'offset-datetime'
    return { date: value.toISOString(), kind }
  }
  if (typeof value === 'number') {
    if (Number.isNaN(value) || !Number.isFinite(value) || Object.is(value, -0)) return { number: Object.is(value, -0) ? '-0' : String(value) }
    return value
  }
  if (Array.isArray(value)) return value.map(tag)
  if (typeof value === 'object' && value !== null) return { table: Object.entries(value).map(([k, v]) => [k, tag(v)]) }
  return value
}

function run(toml: string): unknown {
  try {
    return { value: tag(parse(toml)) }
  } catch (error) {
    if (!(error instanceof TomlError)) throw error
    return { error: { line: error.line, column: error.column, message: error.message } }
  }
}

const nest = (depth: number) => `a = ${'['.repeat(depth)}${']'.repeat(depth)}`

const SETTINGS = `# Wavi scripts
[scripts]
setup = "npm install"
run = ["npm run dev", "echo done"]
archive = '''
rm -rf node_modules
'''
test = "npm test"

[other]
key = 1
`

// [name, document]
const VALID: Array<[string, string]> = [
  ['empty document', ''],
  ['only comments and blank lines', '# a\n\n   # b\r\n\t\n'],
  ['BOM then a key', '\uFEFFa = 1'],
  ['a settings file', SETTINGS],
  ['CRLF line ends', 'a = 1\r\nb = "x"\r\n[t]\r\nc = true\r\n'],
  ['bare, quoted and literal keys', 'bare-key_1 = 1\n"quoted key" = 2\n\'literal.key\' = 3\n"" = 4\n"é" = 5\n"中文" = 6'],
  ['numeric keys come first, as JS orders them', 'b = 1\n1 = 2\n0 = 3\n"01" = 4\n4294967295 = 5\n4294967294 = 6'],
  ['__proto__ and constructor keys', '__proto__ = 1\nconstructor = 2\n[toString]\nvalueOf = 3'],
  ['dotted keys with spaces', 'a . b . c = 1\na.d = 2\n"x.y".z = 3'],
  ['basic string escapes', 'a = "tab\\tnew\\nret\\rback\\bform\\fesc\\equote\\"slash\\\\"'],
  ['unicode escapes', 'a = "\\u00e9\\U0001F600\\x41\\u4E2D"'],
  ['literal string keeps backslashes', "a = 'C:\\path\\to\\n'"],
  ['multiline basic string trims the first newline', 'a = """\nline1\nline2"""'],
  ['multiline basic string with CRLF first newline', 'a = """\r\nline1\r\nline2"""'],
  ['line-ending backslash', 'a = """\nThe quick \\\n\n   brown \\\n   fox."""'],
  ['line-ending backslash with trailing spaces', 'a = """a \\   \n   b"""'],
  ['multiline string ending in 4 and 5 quotes', 'a = """x""""\nb = """y"""""'],
  ['multiline literal string', "a = '''\nraw \\n text\n'''\nb = '''x''''"],
  ['quotes inside strings', 'a = "it\'s"\nb = \'say "hi"\'\nc = """one "" two"""'],
  ['tabs inside strings', 'a = "a\tb"'],
  ['integers', 'a = 0\nb = +0\nc = -0\nd = 42\ne = -17\nf = +99\ng = 1_000\nh = 9007199254740991\ni = -9007199254740991'],
  ['hex, octal and binary', 'a = 0xDEADbeef\nb = 0xdead_beef\nc = 0o755\nd = 0b1101_0110\ne = 0x00000000000000000001\nf = 0x1FFFFFFFFFFFFF'],
  ['floats', 'a = 3.14\nb = -0.01\nc = 5e+22\nd = 1e06\ne = -2E-2\nf = 6.626e-34\ng = 224_617.445_991\nh = 0.0\ni = -0.0\nj = 0e5\nk = 1e400\nl = 1.7976931348623157e308\nm = 0.1'],
  ['infinities and NaN', 'a = inf\nb = +inf\nc = -inf\nd = nan\ne = +nan\nf = -nan'],
  ['booleans', 'a = true\nb = false'],
  ['offset date-times', 'a = 1979-05-27T07:32:00Z\nb = 1979-05-27T00:32:00-07:00\nc = 1979-05-27T00:32:00.999999-07:00\nd = 1979-05-27 07:32:00Z\ne = 2024-01-01t10:00:00z\nf = 2024-01-01T10:00:00+23:59\ng = 2024-01-01T10:00:00-00:00\nh = 2024-01-01T10:00Z\ni = 2024-01-01T10:00+05:30'],
  ['local date-times', 'a = 1979-05-27T07:32:00\nb = 1979-05-27T00:32:00.5\nc = 2024-01-01 10:00:00\nd = 2024-01-01T10:00\ne = 2024-01-01t10:00:00.123456'],
  ['local dates', 'a = 1979-05-27\nb = 0000-01-01\nc = 9999-12-31\nd = 2024-02-29'],
  ['local times', 'a = 07:32:00\nb = 00:32:00.999999\nc = 10:00\nd = 23:59:59.5\ne = 00:00:00.000'],
  ['days past the month end roll over', 'a = 2024-02-30\nb = 2023-02-29\nc = 2024-04-31\nd = 2024-02-31T10:00:00+05:00\ne = 2024-12-31\nf = 2100-02-29\ng = 2000-02-29T23:59:59.999-23:59'],
  ['a date then a space and a non-digit', 'a = 2024-01-01 # comment'],
  ['date-like heuristic falls back to a number', 'a = 1\n-------------- = 1'],
  ['arrays', 'a = []\nb = [1, 2, 3]\nc = ["a", 1, true, 1.5, 1979-05-27]\nd = [[1, 2], ["x"]]\ne = [\n  1,\n  2, # comment\n]\nf = [ { x = 1 }, { y = [2] } ]'],
  ['inline tables', 'a = {}\nb = { x = 1, y = "two" }\nc = { a.b = 1, a.c = 2 }\nd = { x = 1, }\ne = {\n  x = 1, # c\n  y = 2\n}\nf = { x = { y = { z = 1 } } }'],
  ['tables and subtables', '[a]\nx = 1\n[a.b]\ny = 2\n[a.b.c]\n[d.e]\nz = 3\n[d]\nw = 4'],
  ['array of tables', '[[p]]\nname = "a"\n[[p]]\nname = "b"\n[p.sub]\nx = 1\n[[p.items]]\ny = 1\n[[p.items]]\ny = 2'],
  ['array of tables under dotted parents', '[[a.b]]\nx = 1\n[a]\ny = 2\n[[a.b]]\nx = 3'],
  ['dotted keys inside a table define subtables', '[t]\na.b = 1\na.c = 2\n[t.x]\ny = 1'],
  ['whitespace and comments around everything', '  a   =   1   # c\n\t[ t ]  # c\n  [[ arr ]] # c\n b = 2'],
  ['table headers with quoted parts', '["a.b"]\nx = 1\n[\'c\'."d e"]\ny = 2'],
  ['a key that is a number-like word', 'inf = 1\nnan = 2\ntrue = 3\n1979-05-27 = 4\n123 = 5'],
  ['nesting 100 levels', nest(100)]
]

const INVALID: Array<[string, string]> = [
  ['control character in a comment', '# a\u0001b'],
  ['CR alone in a comment', '# a\rb\na = 1'],
  ['DEL in a comment', 'a = 1 # \u007f'],
  ['table defined twice', '[a]\n[a]'],
  ['key defined twice', 'a = 1\na = 2'],
  ['value then a table of its name', 'a = 1\n[a]'],
  ['table then a dotted key into it from the root', '[a.b]\n[x]\n[a]\nb.c = 1'],
  ['dotted key then the table header', 'a.b = 1\n[a]'],
  ['array of tables then a table of its name', '[[a]]\n[a]'],
  ['table then an array of tables of its name', '[a]\n[[a]]'],
  ['inline table then a table header into it', 'a = { b = 1 }\n[a.c]'],
  ['inline table then a dotted key into it', 'a = { b = 1 }\na.c = 2'],
  ['static array then an array of tables', 'a = [1]\n[[a]]'],
  ['unfinished array of tables header', '[[a]\nx = 1'],
  ['two values on one line', 'a = 1 b = 2'],
  ['table header then a value', '[a] b = 1'],
  ['CR without LF after a value', 'a = 1\rb = 2'],
  ['missing key', '= 1'],
  ['empty table header', '[]'],
  ['empty dotted part', 'a..b = 1'],
  ['leading dot', '.a = 1'],
  ['multiline quoted key', '"""a""" = 1'],
  ['space inside a bare key', 'a b = 1'],
  ['illegal character in a key', 'a$ = 1'],
  ['unicode bare key', 'é = 1'],
  ['NUL first in a key', '\u0000 = 1'],
  ['NUL later in a key', 'ab\u0000 = 1'],
  ['key without a value at the end', 'abc'],
  ['key without = on its line', 'abc\n'],
  ['table header without ]', '[abc'],
  ['inline table key defined twice', 'a = { b = 1, b = 2 }'],
  ['inline table dotted key into a value', 'a = { b = 1, b.c = 2 }'],
  ['inline table dotted key into an inline table value', 'a = { b = { c = 1 }, b.d = 2 }'],
  ['inline table dotted key into an array', 'a = { b = [1], b.c = 2 }'],
  ['inline table without a comma', 'a = { b = 1 c = 2 }'],
  ['array without a comma', 'a = [1 2]'],
  ['unfinished inline table', 'a = { b = 1'],
  ['unfinished array', 'a = [1, 2'],
  ['unfinished nested array', 'a = [[1]'],
  ['inline table cut after {', 'a = {'],
  ['inline table cut after a comma', 'a = { b = 1,'],
  ['array cut after [', 'a = ['],
  ['array cut after a comma', 'a = [1,'],
  ['bad word value', 'a = tru'],
  ['bad false', 'a = fals'],
  ['bare word value', 'a = hello'],
  ['no value', 'a ='],
  ['no value then a newline', 'a =\nb = 1'],
  ['bad inf', 'a = +ing'],
  ['bad nan', 'a = nax'],
  ['leading zero', 'a = 01'],
  ['signed hex', 'a = +0x1F'],
  ['leading underscore', 'a = _1'],
  ['double underscore', 'a = 1__0'],
  ['trailing underscore', 'a = 1_'],
  ['underscore after the dot', 'a = 1._5'],
  ['letter in a number', 'a = 12a'],
  ['two dots', 'a = 1.2.3'],
  ['dot without a fraction', 'a = 1.'],
  ['exponent without digits', 'a = 1e'],
  ['exponent sign without digits', 'a = 1e+'],
  ['dot at the start', 'a = .5'],
  ['hex without digits', 'a = 0x'],
  ['hex with a bad digit', 'a = 0xG'],
  ['octal with an 8', 'a = 0o8'],
  ['binary with a 2', 'a = 0b102'],
  ['hex leading underscore', 'a = 0x_1'],
  ['hex trailing underscore', 'a = 0x1_'],
  ['integer past 2^53', 'a = 9007199254740992'],
  ['negative integer past 2^53', 'a = -9007199254740992'],
  ['huge integer', 'a = 123456789012345678901234567890'],
  ['hex past 2^53', 'a = 0x20000000000000'],
  ['date with a letter in the day', 'a = 2024-01-0x'],
  ['date-time without the time colon', 'a = 2024-01-01T1000'],
  ['date-time with a space and one digit', 'a = 2024-01-01 1'],
  ['month 13', 'a = 2024-13-01'],
  ['month 0', 'a = 2024-00-10'],
  ['day 0', 'a = 2024-01-00'],
  ['day 32', 'a = 2024-01-32'],
  ['hour 24', 'a = 2024-01-01T24:00:00Z'],
  ['minute 60', 'a = 2024-01-01T10:60:00Z'],
  ['second 60', 'a = 2024-01-01T10:00:60'],
  ['offset hour 24', 'a = 2024-01-01T10:00:00+24:00'],
  ['offset minute 60', 'a = 2024-01-01T10:00:00+05:60'],
  ['offset without its last digit', 'a = 2024-01-01T10:00:00+05:0'],
  ['fraction without digits', 'a = 2024-01-01T10:00:00.Z'],
  ['time fraction without digits', 'a = 10:00:00.'],
  ['time with hour 24', 'a = 24:00:00'],
  ['time with minute 60', 'a = 23:60:00'],
  ['time with a letter', 'a = 10:0a'],
  ['date with letters in the month', 'a = 2024-ab-c1'],
  ['date with a one-digit month', 'a = 2024-1-01'],
  ['time-like value not starting with a digit', 'a = x1:00'],
  ['time-like value with one digit', 'a = 1a:00'],
  ['date-time with text after Z', 'a = 2024-01-01T10:00:00Zabc'],
  ['control character in a string', 'a = "a\u0001b"'],
  ['newline in a basic string', 'a = "a\nb"'],
  ['newline in a literal string', "a = 'a\nb'"],
  ['CR alone in a multiline string', 'a = """a\rb"""'],
  ['DEL in a string', 'a = "\u007f"'],
  ['bad hex in a unicode escape', 'a = "\\u00G0"'],
  ['unicode escape cut by the end', 'a = "\\u12'],
  ['surrogate unicode escape', 'a = "\\uD800"'],
  ['unicode escape past U+10FFFF', 'a = "\\U00110000"'],
  ['unicode escape with the sign bit', 'a = "\\UFFFFFFFF"'],
  ['unknown escape', 'a = "\\q"'],
  ['line-ending backslash in a basic string', 'a = "a\\ \nb"'],
  ['backslash-space not at a line end', 'a = """a\\ b"""'],
  ['unfinished basic string', 'a = "abc'],
  ['unfinished literal string', "a = 'abc"],
  ['unfinished multiline string', 'a = """abc\n'],
  ['error on line 3 of a long document', 'x = 1\ny = 2\nz = @\nw = 4'],
  ['error on line 10, line numbers of two digits', `${Array.from({ length: 9 }, (_, i) => `k${i} = 1\n`).join('')}bad = [1 2]`],
  ['error after blank lines (empty lines are left out of the code block)', '\n\n\na = ?\n\n'],
  ['error after a CJK and emoji line', 'a = "中文 😀"\nb = 1 c'],
  ['error in a scripts table of a settings file', '[scripts]\nsetup = "npm install\nrun = "x"']
]

// Where the Swift port differs on purpose (Toml.swift's header): the result Swift gives.
const DIVERGENT: Array<[string, string, unknown]> = [
  // V8's legacy date parser reads an offset without a colon (and makes an odd ISO text of it); Swift reads ISO only.
  ['offset without a colon', 'a = 2024-01-01T10:00:00+0500', { error: { line: 1, column: 5, reason: 'invalid date' } }],
  // smol-toml nests 1000 levels; Swift stops after 100.
  ['nesting 101 levels', nest(101), { error: { line: 1, column: 105, reason: 'document contains excessively nested structures. aborting.' } }],
  // Past smol-toml's limit too: the same reason at a different place.
  ['nesting 1001 levels', nest(1001), { error: { line: 1, column: 105, reason: 'document contains excessively nested structures. aborting.' } }]
]

function compute() {
  return {
    valid: VALID.map(([name, toml]) => {
      const out = run(toml) as { value?: unknown }
      expect(out.value, name).toBeDefined()
      return { name, toml, out }
    }),
    invalid: INVALID.map(([name, toml]) => {
      const out = run(toml) as { error?: unknown }
      expect(out.error, name).toBeDefined()
      return { name, toml, out }
    }),
    divergent: DIVERGENT.map(([name, toml, swift]) => ({ name, toml, out: run(toml), swift }))
  }
}

describe('toml vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/toml.json is what smol-toml computes', () => {
    const now = JSON.stringify(packRuns(compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
