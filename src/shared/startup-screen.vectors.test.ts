// Inputs and outputs of startup-screen.ts `ultracodeOnScreen` (the terminal session header's Ultracode mark, PRD F25,
// Figma 147N) for the native app's Swift port to replay (PRD §6.21). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/shared/startup-screen.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/StartupScreenTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { ultracodeOnScreen } from './startup-screen'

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

describe('startup screen vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/startup-screen.json is what the TS computes', () => {
    const now = JSON.stringify({ ultracode: SCREENS.map((screen) => ({ screen, out: ultracodeOnScreen(screen) })) }) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
