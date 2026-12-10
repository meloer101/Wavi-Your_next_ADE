// Inputs and outputs of user-name.ts `cleanFullName` (what of `id -F` the welcome greeting shows), for the native
// app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/main/user-name.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/UserNameTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it, vi } from 'vitest'

vi.mock('electron', () => ({ ipcMain: { handle: () => {} } }))

const { cleanFullName } = await import('./user-name')

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/user-name.json')

const OUTPUTS = [
  '', '\n', 'Jacoy\n', '  Jacob Yu  \nextra', 'Jacob Yu', '\nsecond line', '\r\nx', 'Name\r\n', ' 名字　\n',
  '﻿Zoë\n', 'tab\tinside\n', 'x'.repeat(64), 'x'.repeat(65), '😀'.repeat(32), '😀'.repeat(33), ` ${'y'.repeat(64)} \n`,
  '中文名字\n第二行', ' line\n', 'a b\n'
]

describe('user-name vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/user-name.json is what the TS computes', () => {
    const now = JSON.stringify(OUTPUTS.map((output) => ({ output, out: cleanFullName(output) })), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
