// Inputs and outputs of send-protocol.ts (how text is typed into an agent's TUI, PRD §6.9) for the native app's Swift
// port to replay (PRD §6.21): every agent's profile, the plan for plain, multi-line, long, CJK, slash and control-char
// text, the echo needles, placeholders, the input-line text, and the refusals over a dialog or a menu in both languages.
// Recomputed by this test, so the file cannot drift; `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/send-protocol.vectors.test.ts` writes it after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/SendProtocolTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import { setLang, type Lang } from './i18n'
import {
  becomesPlaceholder,
  echoNeedles,
  inputLineText,
  isBareSlashCommand,
  isSlashText,
  NEWLINE_KEY,
  normalizeSendText,
  PASTE_END,
  PASTE_START,
  pasteTimeoutMs,
  planSend,
  sendProfile,
  sendRefusal,
  SLASH_KEY_GAP_MS,
  SUBMIT_KEY,
  TYPED_CHUNK_CHARS,
  TYPED_CHUNK_GAP_MS,
  utf8ByteLength
} from './send-protocol'
import { packRuns } from './swift-vectors'
import type { AgentKind } from './types'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/send-protocol.json')
const LANGS: Lang[] = ['zh', 'en']
const KINDS: AgentKind[] = [...CLI_AGENTS, 'shell']

const lines = (n: number): string => Array.from({ length: n }, (_, i) => `line ${i}`).join('\n')

const TEXTS: Array<[string, string]> = [
  ['empty', ''],
  ['blank', '  \n\t '],
  ['plain', 'Fix the failing test'],
  ['leading spaces', '   indented start'],
  ['two spaces inside', 'one  two three'],
  ['tab inside', 'name\tvalue'],
  ['spaces then tab', '  x\ty'],
  ['needle cut at 20', 'abcdefghijklmnopqrstuvwxyz'],
  ['cjk', '修复登录页的报错，然后跑一遍测试'],
  ['emoji', '👋🏽 hello 🎉 there, a line long enough to be cut'],
  ['two lines', 'first line\nsecond'],
  ['blank first line', '\n\n  second is first'],
  ['three newlines', 'a\nb\nc\nd'],
  ['ten newlines', lines(11)],
  ['eleven newlines', lines(12)],
  ['crlf and cr', 'one\r\ntwo\rthree'],
  ['control characters', 'bell\u0007 esc\u001b[31m red\u007f nul\u0000'],
  ['800 chars', 'a'.repeat(800)],
  ['801 chars', 'b'.repeat(801)],
  ['1000 chars', 'c'.repeat(1000)],
  ['1001 chars', 'd'.repeat(1001)],
  ['900 cjk chars', '中'.repeat(900)],
  ['image path', '/Users/me/Desktop/shot.png'],
  ['image placeholder', '[Image #1] what is on this screen?'],
  ['bare slash', '/compact'],
  ['bare slash, space after', '/compact '],
  ['slash with argument', '/review src/main.ts'],
  ['slash, two lines', '/plan\nstep one'],
  ['slash, three newlines', '/plan\na\nb\nc'],
  ['long slash', `/explain ${'x'.repeat(850)}`],
  ['long slash over lines', `/explain ${'y'.repeat(120)}\n${'z'.repeat(130)}\n\n  w`],
  ['slash cjk long', `/解释 ${'字'.repeat(820)}`],
  ['double slash', '//not a command'],
  ['slash then space', '/ space'],
  ['slash only', '/']
]

/** Viewports for the refusals: startup dialogs, menus over the input line, and screens with none. */
const SCREENS: Array<[string, string]> = [
  ['empty', ''],
  ['claude input line', 'some reply\n\n❯ \n  ? for shortcuts\n'],
  ['claude trust', 'Do you trust the files in this folder?\n❯ 1. Yes, I trust this folder\n  2. No, exit\n\nEnter to confirm · Esc to cancel'],
  ['codex trust', 'Do you trust the contents of this directory? Working with untrusted contents comes with higher risk.\n› 1. Yes, continue\n  2. No, quit'],
  ['codex update', '✨ Update available! 0.142.5 -> 0.143.0\n› 1. Update now\n  2. Skip\n  3. Skip until next version'],
  ['claude limit menu', "What do you want to do?\n❯ 1. Stop and wait for limit to reset\n  2. Upgrade\nEnter to confirm · Esc to cancel"],
  ['claude permission', 'Do you want to proceed?\n❯ 1. Yes\n  2. No\n Esc to cancel'],
  ['codex model pop-up', 'Switch to a cheaper model?\n› 1. Yes\nPress enter to confirm or esc to go back'],
  ['codex input line', '› Ask Codex to do anything\n\n  ⏎ send   ⌃J newline'],
  ['body text that asks', 'The agent wrote: Do you want to continue with this plan?\n❯ '],
  ['menu above the last 12 lines', 'What do you want to do?\n' + lines(13)],
  ['plain shell', 'm@mac ~ % ls\nREADME.md  src\nm@mac ~ % ']
]

const BYTES = [0, 1, 1023, 1024, 1025, 10 * 1024, 100 * 1024, 700 * 1024, 800 * 1024, 10 * 1024 * 1024]

/** A profile as JSON: an unlimited char budget is null. */
function profileJson(kind: Exclude<AgentKind, 'shell'>): Record<string, unknown> {
  const p = sendProfile(kind)
  return {
    placeholderOverChars: Number.isFinite(p.placeholderOverChars) ? p.placeholderOverChars : null,
    placeholderAtNewlines: p.placeholderAtNewlines,
    placeholderNeedle: p.placeholderNeedle,
    preEnterDelayMs: p.preEnterDelayMs
  }
}

function compute(): unknown {
  const textCases = TEXTS.map(([name, text]) => ({
    name,
    text,
    normalized: normalizeSendText(text),
    bytes: utf8ByteLength(text),
    bareSlash: isBareSlashCommand(text),
    slash: isSlashText(text),
    inputLine: { bracketed: inputLineText(normalizeSendText(text), true), plain: inputLineText(normalizeSendText(text), false) },
    agents: KINDS.map((kind) => ({
      kind,
      placeholder: becomesPlaceholder(text, kind),
      needles: echoNeedles(text, kind),
      plan: planSend(text, kind)
    }))
  }))
  return packRuns({
    note: 'Generated by src/shared/send-protocol.vectors.test.ts. Infinity is null.',
    constants: {
      pasteStart: PASTE_START,
      pasteEnd: PASTE_END,
      submitKey: SUBMIT_KEY,
      newlineKey: NEWLINE_KEY,
      slashKeyGapMs: SLASH_KEY_GAP_MS,
      typedChunkChars: TYPED_CHUNK_CHARS,
      typedChunkGapMs: TYPED_CHUNK_GAP_MS
    },
    profiles: CLI_AGENTS.map((kind) => ({ kind, profile: profileJson(kind) })),
    timeouts: BYTES.map((bytes) => ({ bytes, out: pasteTimeoutMs(bytes) })),
    texts: textCases,
    refusals: LANGS.map((lang) => {
      setLang(lang)
      return {
        lang,
        cases: SCREENS.flatMap(([name, screen]) =>
          [...KINDS, undefined].map((kind) => ({ name, screen, ...(kind ? { kind } : {}), out: sendRefusal(kind, screen) }))
        )
      }
    })
  })
}

describe('send-protocol vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/send-protocol.json is what the TS computes', () => {
    const now = JSON.stringify(compute(), null, 2) + '\n'
    setLang('zh')
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
