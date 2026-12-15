// Inputs and outputs of startup-screen.ts `ultracodeOnScreen` (the terminal session header's Ultracode mark, PRD F25,
// Figma 147N) for the native app's Swift port to replay (PRD §6.21). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/startup-screen.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/StartupScreenTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { withLang } from './i18n'
import { blockedAction, blockedReasonOf, readScreen, ultracodeOnScreen } from './startup-screen'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/startup-screen.json')

const box = (top: string, bottom = '─'.repeat(60)) => ['● done', '', top, '› ', bottom, '  ⏵⏵ auto mode on'].join('\n')
const SCREENS = [
  box(`${'─'.repeat(48)} ultracode ──`),
  box(`${'─'.repeat(48)}ultracode─`),
  box(`${'─'.repeat(50)} ultracode`),
  box(`${'─'.repeat(50)} ultracode   `),
  box(`${'─'.repeat(50)}  ultracode`),
  box(`${'─'.repeat(50)}\tultracode\t─`),
  box('─'.repeat(60)),
  box(`${'─'.repeat(40)} ULTRACODE ──`),
  box(`${'─'.repeat(40)} ultracodes ──`),
  box(`${'─'.repeat(7)} ultracode ─`),
  box('╭' + '─'.repeat(58) + '╮', `╰${'─'.repeat(40)} ultracode ─╯`),
  'Select model\n❯ 1. Opus',
  '',
  'ultracode\n───────',
  '──────── ultracode\r\nmore',
  '中文 ──────── 中文 ultracode ──'
]

/** Startup dialogs and shell questions: Claude's trust, Codex's (before and since 0.167), its hooks review and update. */
const DIALOGS: { kind: 'claude' | 'codex' | 'shell'; screen: string }[] = [
  { kind: 'claude', screen: 'Do you trust the files in this folder?\n❯ 1. Yes, I trust this folder\n  2. No, exit' },
  { kind: 'codex', screen: '> You are in /x\n\n  Do you trust the contents of this directory? Working' },
  { kind: 'codex', screen: 'Folder access\nTrust this folder? Codex can read, edit, and run files here.\n› 1. Trust and continue\n  2. Open restricted' },
  { kind: 'codex', screen: 'Hooks need review\n1 hook is new or changed.\nHooks can run outside the sandbox after you trust them.\n› 1. Trust all and continue\n  2. Continue without trusting (hooks won\'t run)' },
  { kind: 'codex', screen: 'Hooks need review' },
  { kind: 'codex', screen: 'Update available! 0.168.0\n› 1. Update now\n  2. Skip\n  3. Skip until next version' },
  { kind: 'shell', screen: 'Would you like to update? [Y/n]' },
  { kind: 'codex', screen: '› Trust all of it\n  OpenAI Codex' }
]

function dialogVectors(): unknown[] {
  return DIALOGS.map(({ kind, screen }) => {
    const reason = blockedReasonOf(readScreen(kind, screen))
    const action = (lang: 'zh' | 'en'): string | null => (reason ? withLang(lang, () => blockedAction(reason)) : null)
    return { kind, screen, dialog: readScreen(kind, screen).dialog, zh: action('zh'), en: action('en') }
  })
}

describe('startup screen vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/startup-screen.json is what the TS computes', () => {
    const dialogs = dialogVectors()
    const now = JSON.stringify({ ultracode: SCREENS.map((screen) => ({ screen, out: ultracodeOnScreen(screen) })), dialogs }) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
