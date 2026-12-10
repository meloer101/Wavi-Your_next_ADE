// Inputs and outputs of confirm-spec.ts (the limits a confirmation request is held to) and confirm.ts (the sheet's
// buttons, which one Return presses), in both languages, for the native app's Swift port to replay (PRD §6.21: the TS
// implementation is the behaviour reference until N5). `WAVI_WRITE_VECTORS=1 npx vitest run
// src/main/confirm.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/ConfirmOptionsTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, it, vi } from 'vitest'
import type { Lang } from '@shared/i18n'
import type { ConfirmOptions } from '@shared/lifecycle'
import { packRuns } from '@shared/swift-vectors'

const shown = vi.hoisted(() => [] as unknown[])
vi.mock('electron', () => ({
  BrowserWindow: {},
  dialog: {
    showMessageBox: async (options: unknown) => {
      shown.push(options)
      return { response: 0 }
    }
  },
  ipcMain: { handle: () => {}, on: () => {} }
}))
vi.mock('./app-windows', () => ({ hostWindowFor: () => null }))

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/confirm.json')

let confirm: typeof import('./confirm').confirm
let parseConfirmOptions: typeof import('./confirm-spec').parseConfirmOptions
let setLang: (lang: Lang) => void

beforeAll(async () => {
  vi.resetModules()
  ;({ confirm } = await import('./confirm'))
  ;({ parseConfirmOptions } = await import('./confirm-spec'))
  ;({ setLang } = await import('@shared/i18n'))
})

const x = (n: number) => 'x'.repeat(n)

// [name, the request as JSON]
const REQUESTS: Array<[string, unknown]> = [
  ['the least', { message: 'Quit?', confirmLabel: 'Quit' }],
  ['everything', { message: 'm', detail: 'd', confirmLabel: 'c', cancelLabel: 'k', destructive: true }],
  ['not destructive', { message: 'm', confirmLabel: 'c', destructive: false }],
  ['null', null],
  ['a string', 'x'],
  ['a number', 1],
  ['an array', ['m', 'c']],
  ['empty object', {}],
  ['no confirm label', { message: 'm' }],
  ['an empty message', { message: '', confirmLabel: 'c' }],
  ['a message at the limit', { message: x(500), confirmLabel: 'c' }],
  ['a message past the limit', { message: x(501), confirmLabel: 'c' }],
  ['a label at the limit', { message: 'm', confirmLabel: x(40) }],
  ['a label past the limit', { message: 'm', confirmLabel: x(41) }],
  ['limits count UTF-16 units', { message: 'm', confirmLabel: '😀'.repeat(20) + 'x' }],
  ['a NUL', { message: 'a\u0000b', confirmLabel: 'c' }],
  ['a NUL in the detail', { message: 'm', detail: '\u0000', confirmLabel: 'c' }],
  ['detail null', { message: 'm', detail: null, confirmLabel: 'c' }],
  ['an empty detail', { message: 'm', detail: '', confirmLabel: 'c' }],
  ['a detail past the limit', { message: 'm', detail: x(501), confirmLabel: 'c' }],
  ['a cancel label past the limit', { message: 'm', confirmLabel: 'c', cancelLabel: x(41) }],
  ['cancel label not a string', { message: 'm', confirmLabel: 'c', cancelLabel: 1 }],
  ['destructive as a string', { message: 'm', confirmLabel: 'c', destructive: 'true' }],
  ['destructive null', { message: 'm', confirmLabel: 'c', destructive: null }],
  ['a message that is not a string', { message: 5, confirmLabel: 'c' }],
  ['extra keys', { message: 'm', confirmLabel: 'c', other: 1 }],
  ['CJK', { message: '要退出吗？', detail: '会话会结束。', confirmLabel: '退出', cancelLabel: '先不' }]
]

const SHEETS: ConfirmOptions[] = [
  { message: 'm', confirmLabel: 'Quit' },
  { message: 'm', confirmLabel: 'Quit', destructive: true },
  { message: 'm', confirmLabel: 'Quit', destructive: false },
  { message: 'm', detail: 'd', confirmLabel: 'Remove', cancelLabel: 'Keep', destructive: true }
]

async function compute() {
  const parse = REQUESTS.map(([name, raw]) => {
    try {
      return { name, raw: JSON.stringify(raw), out: parseConfirmOptions(raw) }
    } catch (error) {
      return { name, raw: JSON.stringify(raw), error: (error as Error).message }
    }
  })
  const sheets: Record<string, unknown[]> = {}
  for (const lang of ['zh', 'en'] as const) {
    setLang(lang)
    sheets[lang] = []
    for (const options of SHEETS) {
      shown.length = 0
      await confirm(options)
      const { buttons, defaultId, cancelId } = shown[0] as { buttons: string[]; defaultId: number; cancelId: number }
      sheets[lang].push({ options, buttons, defaultId, cancelId })
    }
  }
  setLang('zh')
  return { parse, sheets }
}

describe('confirm vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/confirm.json is what the TS computes', async () => {
    const now = JSON.stringify(packRuns(await compute()), null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
