// Inputs and outputs of i18n.ts `resolveLang` (设置 · 外观 · 语言 against the system's preferred languages), for the
// native app's Swift port to replay (PRD §6.21: the TS implementation is the behaviour reference until N5).
// `WAVI_WRITE_VECTORS=1 npx vitest run src/shared/i18n.vectors.test.ts` writes the file after a deliberate change.
// Replayed by mac/WaviPackage/Tests/WaviKitTests/LangTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { resolveLang, type LanguagePreference } from './i18n'

const FILE = join(__dirname, '../../mac/WaviPackage/Tests/WaviKitTests/Vectors/i18n.json')

const PREFERRED: string[][] = [
  [], ['zh-Hans-CN'], ['zh-Hant-TW'], ['zh'], ['ZH'], ['zh_CN'], ['en-US'], ['en'], ['EN_gb'], ['fr-FR'], ['fr-FR', 'zh-CN'],
  ['ja-JP', 'en-US', 'zh-CN'], ['zhx'], ['en-'], ['-en'], ['_zh'], [''], ['zh-'], ['english'], ['de', 'fr'], ['yue-Hant-HK'],
  ['zh–CN'], ['İ', 'en'], ['Zh-hans']
]
const PREFERENCES: LanguagePreference[] = ['system', 'zh', 'en']

describe('i18n vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/i18n.json is what the TS computes', () => {
    const value = PREFERENCES.flatMap((preference) => PREFERRED.map((preferred) => ({ preference, preferred, out: resolveLang(preference, preferred) })))
    const now = JSON.stringify(value, null, 2) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
