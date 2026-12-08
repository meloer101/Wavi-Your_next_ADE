import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { bootLogoScript, chromeSvg, chromeSvgFile, COMBINE_END, combineCss, EDGE, edgeFor, iconSvg, LETTERS, plateSvg, PLATE, WORD } from './wavi-logo'

const root = join(__dirname, '../../..')

/** Every file drawn from wavi-logo.ts. `WAVI_WRITE_LOGO=1 npx vitest run src/renderer/ui/wavi-logo.test.ts` writes them. */
const GENERATED: Record<string, () => string> = {
  'build/icon.svg': () => iconSvg('mac'),
  'build/icon-ios.svg': () => iconSvg('full'),
  'src/renderer/public/boot-logo.js': bootLogoScript,
  'site/src/assets/home/logo.svg': () => chromeSvgFile('W', 'wl', 28),
  'site/src/assets/home/wordmark.svg': () => chromeSvgFile('WAVI', 'ww', 128),
  'site/src/styles/combine.css': combineCss
}

describe('chromeSvg', () => {
  it('draws one group per letter, each with its five layers', () => {
    const word = chromeSvg('WAVI', 'x')
    expect(word.inner.match(/data-letter=/g)).toHaveLength(4)
    for (const layer of ['glow', 'yellow', 'red', 'blue', 'silver']) {
      expect(word.inner.match(new RegExp(`data-layer="${layer}"`, 'g'))).toHaveLength(4)
    }
    expect(chromeSvg('W', 'x').inner.match(/data-letter=/g)).toHaveLength(1)
  })

  it('keeps every id under its prefix, so two logos on a page do not share gradients', () => {
    const { inner } = chromeSvg('W', 'abc')
    const ids = [...inner.matchAll(/id="([^"]+)"/g)].map((m) => m[1])
    expect(ids.length).toBeGreaterThan(0)
    expect(ids.every((id) => id!.startsWith('abc-'))).toBe(true)
    for (const [, ref] of inner.matchAll(/url\(#([^)]+)\)/g)) expect(ids).toContain(ref)
  })

  it('pushes the coloured copies off by the edge, and further when the logo is small', () => {
    expect(chromeSvg('W', 'x').inner).toContain('data-layer="blue" transform="translate(-4.5 -2.7)"')
    expect(edgeFor(WORD.height)).toBe(EDGE)
    expect(edgeFor(36)).toBeCloseTo(WORD.height / 36)
  })

  it('frames the W alone in a box narrower than the wordmark', () => {
    const w = chromeSvg('W', 'x')
    const word = chromeSvg('WAVI', 'x')
    expect(w.height).toBe(word.height)
    expect(w.width).toBeLessThan(word.width / 2)
  })
})

describe('plateSvg', () => {
  it('frames the wordmark with the plate padding and knocks every letter out of one path', () => {
    const plate = plateSvg()
    expect(plate.width).toBeCloseTo(WORD.width + 2 * PLATE.padX)
    expect(plate.height).toBeCloseTo(WORD.height + 2 * PLATE.padY)
    expect(plate.viewBox).toBe(`${-PLATE.padX} ${-PLATE.padY} ${plate.width} ${plate.height}`)
    for (const letter of LETTERS) expect(plate.d).toContain(letter)
    expect(plate.d.match(/Z/g)).toHaveLength(LETTERS.length + 1)
  })
})

describe('the 合色 timing', () => {
  it('settles within a second', () => {
    expect(COMBINE_END).toBeLessThanOrEqual(1000)
  })
})

describe('generated files', () => {
  it.each(Object.keys(GENERATED))('%s matches wavi-logo.ts', (file) => {
    const want = GENERATED[file]!()
    if (process.env.WAVI_WRITE_LOGO === '1') writeFileSync(join(root, file), want)
    expect(readFileSync(join(root, file), 'utf8')).toBe(want)
  })

  it('every letter of the wordmark is in the boot screen', () => {
    const boot = readFileSync(join(root, 'src/renderer/public/boot-logo.js'), 'utf8')
    for (const d of LETTERS) expect(boot).toContain(d)
  })
})
