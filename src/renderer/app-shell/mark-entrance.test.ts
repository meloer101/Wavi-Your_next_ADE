import { describe, expect, it } from 'vitest'
import { COMBINED, combineEntrance, ENTRANCE, entranceTimes, entranceTracks, greetingOffset, type EntranceTrack } from './mark-entrance'
import { COMBINE } from '../ui/wavi-logo'

const geometry = { dx: 140, dy: 0, size: 36, rest: 2 }
const markMotion = (tracks: EntranceTrack[]) => tracks.find((t) => t.target === 'mark' && 'translate' in t.keyframes[0]!)!
const greeting = (tracks: EntranceTrack[]) => tracks.find((t) => t.target === 'greeting')!
const layers = (tracks: EntranceTrack[]) => tracks.filter((t) => typeof t.target === 'object' && 'layer' in t.target)
const parsePx = (v: unknown) => Number(String(v).split('px')[0])

describe('entranceTimes', () => {
  it('brings the W together before it settles; the settle, the slide and the rest follow in order', () => {
    const t = entranceTimes({ kind: 'combine' }, 2)
    expect(t.settleStart).toBe(COMBINED)
    expect(t.settleEnd).toBe(t.settleStart + ENTRANCE.settle)
    expect(t.slideEnd).toBe(t.settleEnd + ENTRANCE.slide)
    expect(t.restStart).toBeGreaterThan(t.settleEnd)
    expect(t.restStart).toBeLessThan(t.slideEnd)
  })

  it('skips the 合色 after the boot screen', () => {
    expect(entranceTimes({ kind: 'boot', scale: 8 / 3 }, 2).settleStart).toBe(ENTRANCE.bootSettleDelay)
  })
})

describe('combineEntrance', () => {
  it('flies each coloured copy in from its own side and lands it on its resting offset', () => {
    const copies = combineEntrance().filter((t) => ['blue', 'red', 'yellow'].includes((t.target as { layer: string }).layer))
    expect(copies).toHaveLength(3)
    for (const c of copies) {
      const layer = (c.target as { layer: 'blue' | 'red' | 'yellow' }).layer
      expect(c.keyframes[0]!.transform).toBe(`translate(${COMBINE.fly[layer][0]}px, ${COMBINE.fly[layer][1]}px)`)
      expect(c.keyframes.at(-1)!.transform).toBe('none')
    }
  })

  it('brings the face up white-hot as the copies land, and flares the glow after', () => {
    const tracks = combineEntrance(100)
    const silver = tracks.find((t) => (t.target as { layer: string }).layer === 'silver')!
    expect(silver.options.delay).toBe(100 + COMBINE.silverAt)
    expect(silver.keyframes[0]!.filter).toBe('brightness(3)')
    expect(silver.keyframes.at(-1)!.filter).toBe('brightness(1)')
    const glow = tracks.find((t) => (t.target as { layer: string }).layer === 'glow')!
    expect(glow.options.delay).toBe(100 + COMBINE.glowAt)
  })
})

describe('entranceTracks', () => {
  it('lands on the resting place at its resting size, upright throughout', () => {
    const k = markMotion(entranceTracks({ kind: 'combine' }, geometry)).keyframes
    expect(k[0]).toMatchObject({ translate: '140px 0px', scale: `${ENTRANCE.settleScale}` })
    expect(k.at(-1)).toMatchObject({ scale: '1', translate: '0px 0px' })
    expect(k.every((f) => !('rotate' in f))).toBe(true)
  })

  it('keeps the greeting against the mark: both move with the same easing, from offsets that keep the gap', () => {
    const tracks = entranceTracks({ kind: 'combine' }, geometry)
    const mark = markMotion(tracks).keyframes
    const text = greeting(tracks).keyframes
    // The slide is the last interval of both tracks, with the same easing and timing.
    expect(mark[2]!.offset).toBe(text[1]!.offset)
    expect(mark[2]!.easing).toBe(text[1]!.easing)
    // At the slide's start the mark is dx away and 4/3 its size; its right edge is greetingOffset away from rest.
    const markRight = parsePx(mark[2]!.translate) + (geometry.size / 2) * (Number(mark[2]!.scale) - 1)
    expect(parsePx(text[1]!.translate)).toBeCloseTo(markRight)
    expect(greetingOffset(geometry.dx, ENTRANCE.settleScale, geometry.size)).toBeCloseTo(markRight)
    expect(text[0]!.clipPath).toBe('inset(0 100% 0 0)')
    expect(text.at(-1)!.clipPath).toBe('inset(0 0% 0 0)')
  })

  it('brings the W together in the app, but not after the boot screen, which hands it over formed', () => {
    expect(layers(entranceTracks({ kind: 'combine' }, geometry))).toHaveLength(5)
    const tracks = entranceTracks({ kind: 'boot', scale: 8 / 3 }, geometry)
    expect(layers(tracks)).toHaveLength(0)
    const k = markMotion(tracks).keyframes
    expect(k[0]!.scale).toBe(`${8 / 3}`)
    expect(k[2]!.scale).toBe(`${ENTRANCE.settleScale}`)
    expect(tracks.some((t) => t.target === 'mark' && t.keyframes[0]!.opacity === 0)).toBe(true)
  })

  it('fades the rest in last, in order', () => {
    const t = entranceTimes({ kind: 'combine' }, 2)
    const rest = entranceTracks({ kind: 'combine' }, geometry).filter((x) => typeof x.target === 'object' && 'rest' in x.target)
    expect(rest.map((x) => x.options.delay)).toEqual([t.restStart, t.restStart + ENTRANCE.restStagger])
  })

  it('only fades everything in when motion is reduced', () => {
    const tracks = entranceTracks({ kind: 'reduced' }, geometry)
    expect(tracks).toHaveLength(2 + geometry.rest)
    for (const t of tracks) {
      expect(t.keyframes).toEqual([{ opacity: 0 }, { opacity: 1 }])
      expect(t.options.duration).toBe(ENTRANCE.reducedFade)
    }
  })
})
