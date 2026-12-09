// Inputs and outputs of program-status.ts for the native app's Swift port to replay (PRD §6.21: the TS implementation
// is the behaviour reference until N5). This test recomputes them with the TS functions, so the file cannot drift;
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/program-status.vectors.test.ts` writes it after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/ProgramStatusTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { parseProgramStatus, PROGRAM_STATUS_QUERY, PROGRAM_STATUS_REPLY, ProgramStatusScanner } from './program-status'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/program-status.json')

const b64 = (text: string): string => btoa(String.fromCharCode(...new TextEncoder().encode(text)))
const b64Bytes = (bytes: number[]): string => btoa(String.fromCharCode(...bytes))
const OSC = '\x1b]7501;'
const BEL = '\x07'
const ST = '\x1b\\'

// [name, payload]: every branch of program-status.test.ts, plus the cases its rules imply (length limits in UTF-16
// units, key trimming and case, the forgiving base64 of atob, strict UTF-8 with its BOM, the message cleanup).
const PARSE: Array<[string, string]> = [
  ['root record with kind and message', `state=blocked:app=pi:kind=permission:msg=${b64('Bash: npm test')}`],
  ['CJK message', `state=working:msg=${b64('改 session.ts')}`],
  ['every state: idle', 'state=idle'],
  ['every state: working', 'state=working'],
  ['every state: done', 'state=done'],
  ['every state: blocked', 'state=blocked'],
  ['every state: error', 'state=error'],
  ['every state: clear', 'state=clear'],
  ['every kind: question', 'state=blocked:kind=question'],
  ['every kind: auth', 'state=blocked:kind=auth'],
  ['kind on a non-blocked state is kept', 'state=working:kind=permission'],
  ['unknown kind is dropped', 'state=blocked:kind=coffee'],
  ['kind is case-sensitive', 'state=blocked:kind=Permission'],
  ['child record', 'state=working:id=a1b2'],
  ['child record with an empty id', 'id=:state=done'],
  ['child record whose id key is upper case', 'state=done:ID=x'],
  ['query', '?'],
  ['query with lists', '?state=working'],
  ['empty payload', ''],
  ['unknown state', 'state=sleeping'],
  ['state is case-sensitive', 'state=Working'],
  ['no state', 'kind=permission'],
  ['empty state', 'state='],
  ['keys and values are trimmed, last repeated key wins', ' state = idle : state = done '],
  ['keys are case-insensitive', 'STATE=done:Kind=auth'],
  ['key of 16 units is read', `state=done:${'k'.repeat(16)}=x`],
  ['key longer than 16 units is skipped', 'state=done:statexxxxxxxxxxxxx=idle'],
  ['part without = is skipped', 'garbage:state=done'],
  ['part starting with = is skipped', '=x:state=done'],
  ['one-character message', `state=done:msg=${b64('a')}`],
  ['empty parts', '::state=done::'],
  ['a value keeps its later = signs', 'state=done=x'],
  ['payload of exactly 4096 units', `state=done:pad=${'x'.repeat(4096 - 'state=done:pad='.length)}`],
  ['payload of 4097 units', `state=done:pad=${'x'.repeat(4097 - 'state=done:pad='.length)}`],
  ['oversized message', `state=done:msg=${'A'.repeat(5000)}`],
  ['message with a control character is dropped', `state=done:msg=${b64('a\nb')}`],
  ['message with a C1 control character is dropped', `state=done:msg=${b64('a\u0085b')}`],
  ['message with DEL is dropped', `state=done:msg=${b64('a\u007fb')}`],
  ['bidi controls become spaces', `state=done:msg=${b64('a‮b⁦c‎d')}`],
  ['message whitespace collapses and trims', `state=done:msg=${b64('  a 　  b  ')}`],
  ['message of only spaces', `state=done:msg=${b64('   ')}`],
  ['message of only bidi controls', `state=done:msg=${b64('‏⁩')}`],
  ['message of exactly 120 code points', `state=done:msg=${b64('m'.repeat(120))}`],
  ['message of 121 code points', `state=done:msg=${b64('n'.repeat(121))}`],
  ['message counts code points, not units', `state=done:msg=${b64('😀'.repeat(121))}`],
  ['empty msg', 'state=done:msg='],
  ['unpadded base64', 'state=done:msg=QQ'],
  ['padded base64', 'state=done:msg=QQ=='],
  ['one = where two are needed', 'state=done:msg=QQ='],
  ['base64url alphabet', `state=done:msg=${b64('<<???>>').replaceAll('+', '-').replaceAll('/', '_')}`],
  ['standard alphabet with + and /', `state=done:msg=${b64('<<???>>')}`],
  ['base64 of length 1 mod 4', 'state=done:msg=QUJDR'],
  ['non-zero trailing bits are ignored', 'state=done:msg=QR=='],
  ['characters outside base64', 'state=done:msg=QU*D'],
  ['whitespace inside base64', 'state=done:msg=QU JD'],
  ['three = signs', 'state=done:msg=QQ==='],
  ['invalid UTF-8', `state=done:msg=${b64Bytes([0x61, 0xff, 0x62])}`],
  ['truncated UTF-8 sequence', `state=done:msg=${b64Bytes([0xe6, 0x94])}`],
  ['overlong UTF-8', `state=done:msg=${b64Bytes([0xc0, 0xaf])}`],
  ['UTF-8 surrogate', `state=done:msg=${b64Bytes([0xed, 0xa0, 0x80])}`],
  ['leading UTF-8 BOM is dropped', `state=done:msg=${b64Bytes([0xef, 0xbb, 0xbf, 0x68, 0x69])}`],
  ['NUL in the message', `state=done:msg=${b64Bytes([0x61, 0x00])}`]
]

// [name, chunks]: each chunk is fed in order; the vector holds what each feed returns.
const SCAN: Array<[string, string[]]> = [
  [
    'queries and reports with either terminator, across chunk boundaries',
    ['hello\x1b]7501;?\x07\x1b[c', 'text \x1b]75', '01;state=wor', 'king:app=pi\x1b\\more', '\x1b]0;title\x07 \x1b]7501;state=done\x07\x1b]7501;state=working:id=t1\x07']
  ],
  ['query with ST', [`${OSC}?${ST}`]],
  ['query with lists counts as a query', [`${OSC}?state=working,done${BEL}`]],
  ['two reports in one chunk', [`${OSC}state=working${BEL}x${OSC}state=done${ST}`]],
  ['the earlier terminator ends the sequence (BEL first)', [`${OSC}state=done${BEL}${ST}`]],
  ['the earlier terminator ends the sequence (ST first)', [`${OSC}state=idle${ST}:x${BEL}`]],
  ['introducer split after ESC', ['abc\x1b', ']7501;state=done\x07']],
  ['introducer split after every byte', ['\x1b', ']', '7', '5', '0', '1', ';', 'state=error', '\x07']],
  ['ST split across chunks', [`${OSC}state=done\x1b`, '\\']],
  ['a partial introducer that goes nowhere is dropped', ['x\x1b]7', '9;not ours\x07', `${OSC}state=done${BEL}`]],
  ['an ESC that is not an introducer', ['\x1b[0m\x1b', '[1m']],
  ['other OSC numbers are ignored', ['\x1b]750;state=done\x07\x1b]75011;state=done\x07']],
  ['invalid report yields nothing', [`${OSC}state=sleeping${BEL}`]],
  ['empty payload yields nothing', [`${OSC}${BEL}`]],
  ['payload over 4096 units with a terminator is skipped', [`${OSC}state=done:pad=${'x'.repeat(4100)}${BEL}${OSC}state=idle${BEL}`]],
  ['an unterminated sequence waits for more', [`${OSC}state=done:pad=${'x'.repeat(4000)}`, `${'y'.repeat(70)}${BEL}`]],
  ['an unterminated sequence longer than the limit is dropped whole', [`${OSC}state=done:pad=${'x'.repeat(4100)}`, `${BEL}${OSC}state=working${BEL}`]],
  ['an unterminated sequence at exactly the limit is kept', [`${OSC}${'state=done:pad='}${'z'.repeat(4096 - 'state=done:pad='.length)}`, BEL]],
  ['text after an unterminated limit-exceeding sequence is not rescanned', [`${OSC}${'w'.repeat(5000)}`, `state=done${BEL}`]],
  ['CJK and emoji around a report', [`中文😀${OSC}state=blocked:kind=question:msg=${b64('等你回答')}${BEL}尾巴`]],
  ['a second introducer inside an unterminated body', [`${OSC}state=working${OSC}state=done${BEL}`]],
  ['nothing at all', ['', '']]
]

function compute() {
  const scan = SCAN.map(([name, chunks]) => {
    const scanner = new ProgramStatusScanner()
    return { name, chunks, out: chunks.map((chunk) => scanner.feed(chunk)) }
  })
  return {
    note: 'Generated by src/shared/program-status.vectors.test.ts from src/shared/program-status.ts. Lengths are UTF-16 units, as in JavaScript; null means no status.',
    query: PROGRAM_STATUS_QUERY,
    reply: PROGRAM_STATUS_REPLY,
    parse: PARSE.map(([name, payload]) => ({ name, payload, out: parseProgramStatus(payload) })),
    scan
  }
}

describe('program-status vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/program-status.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
