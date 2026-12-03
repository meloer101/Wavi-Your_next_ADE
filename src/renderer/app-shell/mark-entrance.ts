// The welcome page's entrance (PRD F18 · Figma 124): the chrome W comes together at the card's centre (合色, the
// coloured copies fly in and lock on, the silver face comes up white-hot), settles to its resting size's 4/3, then
// slides left into its place beside the greeting, pulling the greeting out from behind its right edge; the rest of
// the page fades in last. After a cold start the boot screen (public/boot.js) hands over a W that is already formed
// and larger: the 合色 is skipped and the settle also shrinks it.
// Pure: it turns timings and geometry into Web Animations keyframes; EmptyMain plays them.
import { COMBINE, combineTracks } from '../ui/wavi-logo'

export const ENTRANCE = {
  /** After a cold start: the handed-over W fades in, and the settle starts a little after. */
  bootFade: 220,
  bootSettleDelay: 120,
  settle: 380,
  slide: 520,
  /** The rest of the page starts this far into the slide. */
  restAt: 0.7,
  restDuration: 240,
  restStagger: 40,
  /** Reduced motion: everything just fades in. */
  reducedFade: 160,
  /** The mark's size while it settles, relative to its resting size (48 over 36). */
  settleScale: 4 / 3
} as const

const EASE_OUT = 'cubic-bezier(0.33, 1, 0.68, 1)'
const EASE_IN_OUT = 'cubic-bezier(0.65, 0, 0.35, 1)'

export type EntranceStart =
  /** The welcome page appears while the app is in use: the W comes together first. */
  | { kind: 'combine' }
  /** After the boot screen: the W is already formed, `scale` times its resting size. */
  | { kind: 'boot'; scale: number }
  | { kind: 'reduced' }

/** The W's chrome layers (wavi-logo.ts): the coloured copies fly in, the face and the glow come up. */
export type ChromeLayerTarget = 'blue' | 'red' | 'yellow' | 'silver' | 'glow'

export type EntranceTarget = 'mark' | 'greeting' | { layer: ChromeLayerTarget } | { rest: number }

export interface EntranceTrack {
  target: EntranceTarget
  keyframes: Keyframe[]
  options: KeyframeAnimationOptions
}

export interface EntranceGeometry {
  /** Where the mark starts, relative to its resting centre (px). */
  dx: number
  dy: number
  /** The mark's resting width (px). */
  size: number
  /** How many elements make up "the rest" (subtitle, shortcut row or open button, install block). */
  rest: number
}

export interface EntranceTimes {
  settleStart: number
  settleEnd: number
  slideEnd: number
  restStart: number
  end: number
}

/** When the W has come together (ms): the last copy has landed and the face has settled. */
export const COMBINED = COMBINE.silverAt + COMBINE.flash

export function entranceTimes(start: EntranceStart, rest: number): EntranceTimes {
  const settleStart = start.kind === 'boot' ? ENTRANCE.bootSettleDelay : COMBINED
  const settleEnd = settleStart + ENTRANCE.settle
  const slideEnd = settleEnd + ENTRANCE.slide
  const restStart = settleEnd + ENTRANCE.restAt * ENTRANCE.slide
  const end = Math.max(slideEnd, restStart + Math.max(0, rest - 1) * ENTRANCE.restStagger + ENTRANCE.restDuration)
  return { settleStart, settleEnd, slideEnd, restStart, end }
}

/**
 * Where the greeting sits, horizontally, relative to its resting place when the mark is `dx` from its own and `scale`
 * times its size: its left edge stays the resting gap away from the mark's right edge.
 */
export function greetingOffset(dx: number, scale: number, size: number): number {
  return dx + (size / 2) * (scale - 1)
}

const px = (x: number, y: number): string => `${x}px ${y}px`

/** 合色 on the W (wavi-logo.ts combineTracks), aimed at its layers. */
export function combineEntrance(delay = 0): EntranceTrack[] {
  return combineTracks(delay).map((t) => ({ target: { layer: t.layer }, keyframes: t.keyframes as Keyframe[], options: t.options }))
}

export function entranceTracks(start: EntranceStart, g: EntranceGeometry): EntranceTrack[] {
  if (start.kind === 'reduced') {
    const fade = (target: EntranceTarget): EntranceTrack => ({
      target,
      keyframes: [{ opacity: 0 }, { opacity: 1 }],
      options: { duration: ENTRANCE.reducedFade, easing: 'ease-out', fill: 'backwards' }
    })
    return [fade('mark'), fade('greeting'), ...Array.from({ length: g.rest }, (_, i) => fade({ rest: i }))]
  }
  const t = entranceTimes(start, g.rest)
  const k0 = start.kind === 'boot' ? start.scale : ENTRANCE.settleScale
  const at = (ms: number): number => ms / t.slideEnd
  const tracks: EntranceTrack[] = []
  // The mark: hold, settle to 4/3 of its resting size (shrinking after a cold start), then slide home.
  tracks.push({
    target: 'mark',
    keyframes: [
      { offset: 0, scale: `${k0}`, translate: px(g.dx, g.dy) },
      { offset: at(t.settleStart), scale: `${k0}`, translate: px(g.dx, g.dy), easing: EASE_OUT },
      { offset: at(t.settleEnd), scale: `${ENTRANCE.settleScale}`, translate: px(g.dx, g.dy), easing: EASE_IN_OUT },
      { offset: 1, scale: '1', translate: px(0, 0) }
    ],
    options: { duration: t.slideEnd, fill: 'backwards' }
  })
  if (start.kind === 'boot') {
    tracks.push({ target: 'mark', keyframes: [{ opacity: 0 }, { opacity: 1 }], options: { duration: ENTRANCE.bootFade, easing: 'linear', fill: 'backwards' } })
  } else {
    tracks.push(...combineEntrance())
  }
  // The greeting travels with the mark's right edge and is revealed from behind it, with the slide's own easing.
  const from = greetingOffset(g.dx, ENTRANCE.settleScale, g.size)
  tracks.push({
    target: 'greeting',
    keyframes: [
      { offset: 0, translate: px(from, 0), clipPath: 'inset(0 100% 0 0)' },
      { offset: at(t.settleEnd), translate: px(from, 0), clipPath: 'inset(0 100% 0 0)', easing: EASE_IN_OUT },
      { offset: 1, translate: px(0, 0), clipPath: 'inset(0 0% 0 0)' }
    ],
    options: { duration: t.slideEnd, fill: 'backwards' }
  })
  for (let i = 0; i < g.rest; i++) {
    tracks.push({
      target: { rest: i },
      keyframes: [{ opacity: 0, translate: px(0, 4) }, { opacity: 1, translate: px(0, 0) }],
      options: { duration: ENTRANCE.restDuration, delay: t.restStart + i * ENTRANCE.restStagger, easing: EASE_OUT, fill: 'backwards' }
    })
  }
  return tracks
}
