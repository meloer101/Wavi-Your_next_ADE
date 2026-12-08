// The Wavi logo (Figma Logo page, "Logo 母版 · V2 镀银", 2105:268; letterforms W1 · V2, 2090:301): WAVI in sharp italic
// capitals, chrome-plated. One source for every place it is drawn: the welcome page (ChromeLogo), the sidebar's plate
// (plateSvg), the boot screen
// (public/boot-logo.js), the app icon (build/icon.svg, the iPhone's AppIcon) and the website (site/src/assets/home).
// Those files are written from here by wavi-logo.test.ts (WAVI_WRITE_LOGO=1), never edited by hand.
//
// Chrome is five layers, back to front: a soft blue glow, then yellow, red and blue copies pushed off the letter
// (yellow and red down-right, blue up-left), then the silver face: a sky gradient with two pale-blue clouds and
// scanlines. All coordinates are in the wordmark's own units: 778 × 231, the W at the left.

/** The wordmark's size in its own units. */
export const WORD = { width: 778, height: 231 } as const

/** W, A, V, I: one closed outline each, in wordmark units. */
export const LETTERS = [
  'M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z',
  'M218.3 231.1 L301.2 200.0 L388.0 82.2 L411.4 226.1 L468.0 204.9 L437.1 15.5 L448.5 0.0 L365.6 31.1 Z',
  'M478.5 231.1 L561.4 200.0 L708.8 0.0 L625.9 31.1 L539.1 148.9 L515.6 4.9 L459.1 26.1 L490.0 215.5 Z',
  'M655.9 227.7 L720.8 203.4 L778.2 3.4 L713.2 27.7 Z'
] as const

/** The W's box in wordmark units. */
export const W_BOX = { x: 0, y: 0, width: 308, height: 231 } as const

/** Room around the letters for the pushed-off copies and the glow (wordmark units). */
const PAD = 14

export const CHROME = {
  glow: '#8fb6ff',
  glowOpacity: 0.55,
  glowBlur: 12,
  yellow: '#f2c230',
  red: '#e2452c',
  blue: '#2f47e8',
  /** Top to bottom. */
  sky: [
    [0, '#ffffff'],
    [0.28, '#cfdcf6'],
    [0.5, '#f4f6ff'],
    [0.72, '#d9c3dd'],
    [1, '#f7ead8']
  ],
  clouds: [
    { cx: 233, cy: 80, r: 280, color: '#6f93e6', opacity: 0.55 },
    { cx: 583, cy: 127, r: 230, color: '#7f9ff0', opacity: 0.45 }
  ],
  scanline: { pitch: 4, height: 1.2, color: '#1a1a2a', opacity: 0.35 }
} as const

/** How far each coloured copy sits from the letter, per unit of edge (x, y). */
export const LAYER_OFFSET: Record<'yellow' | 'red' | 'blue', readonly [number, number]> = {
  yellow: [1, 1.8],
  red: [1, 1],
  blue: [-1, -0.6]
}

/** The edge (wordmark units) at full size; small marks pass a larger one so the colours stay a pixel wide. */
export const EDGE = 4.5

/** The edge that keeps the coloured copies at least `px` wide when the wordmark is drawn `height` px tall. */
export function edgeFor(height: number, px = 1): number {
  return Math.max(EDGE, (px * WORD.height) / height)
}

export interface ChromeSvg {
  viewBox: string
  /** The SVG's inner markup (defs and layers), for an <svg> with the viewBox above. */
  inner: string
  /** The viewBox's width and height. */
  width: number
  height: number
}

const r = (n: number) => Math.round(n * 100) / 100

/**
 * The chrome logo: `letters` 'W' for the mark, 'WAVI' for the wordmark. Every letter is a group (data-letter="0".."3")
 * holding its layers (data-layer); the coloured copies are each a <g> carrying the resting offset around a <path> that
 * animations may move. `id` prefixes the gradient, pattern and filter ids so several logos can share a page.
 */
export function chromeSvg(letters: 'W' | 'WAVI', id: string, edge = EDGE): ChromeSvg {
  const box = letters === 'W' ? W_BOX : { x: 0, y: 0, ...WORD }
  const x = box.x - PAD
  const y = box.y - PAD
  const width = box.width + 2 * PAD
  const height = box.height + 2 * PAD
  const sky = CHROME.sky.map(([o, c]) => `<stop offset="${o}" stop-color="${c}"/>`).join('')
  const clouds = CHROME.clouds
    .map(
      (c, i) =>
        `<radialGradient id="${id}-c${i}" gradientUnits="userSpaceOnUse" cx="${c.cx}" cy="${c.cy}" r="${c.r}">` +
        `<stop offset="0" stop-color="${c.color}" stop-opacity="${c.opacity}"/><stop offset="1" stop-color="${c.color}" stop-opacity="0"/></radialGradient>`
    )
    .join('')
  const s = CHROME.scanline
  const defs =
    `<defs><linearGradient id="${id}-sky" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="${WORD.height}">${sky}</linearGradient>${clouds}` +
    `<pattern id="${id}-scan" width="${s.pitch}" height="${s.pitch}" patternUnits="userSpaceOnUse"><rect width="${s.pitch}" height="${s.height}" fill="${s.color}" fill-opacity="${s.opacity}"/></pattern>` +
    `<filter id="${id}-glow" x="-30%" y="-60%" width="160%" height="220%"><feGaussianBlur stdDeviation="${CHROME.glowBlur}"/></filter></defs>`
  const copy = (layer: 'yellow' | 'red' | 'blue', d: string) => {
    const [dx, dy] = LAYER_OFFSET[layer]
    return `<g data-layer="${layer}" transform="translate(${r(dx * edge)} ${r(dy * edge)})"><path d="${d}" fill="${CHROME[layer]}"/></g>`
  }
  const face = ['sky', 'c0', 'c1', 'scan'].map((f) => `<path d="{d}" fill="url(#${id}-${f})"/>`).join('')
  const groups = LETTERS.slice(0, letters === 'W' ? 1 : 4)
    .map(
      (d, i) =>
        `<g data-letter="${i}">` +
        `<g data-layer="glow" opacity="${CHROME.glowOpacity}"><path d="${d}" fill="${CHROME.glow}" filter="url(#${id}-glow)"/></g>` +
        copy('yellow', d) +
        copy('red', d) +
        copy('blue', d) +
        `<g data-layer="silver">${face.replaceAll('{d}', d)}</g>` +
        `</g>`
    )
    .join('')
  return { viewBox: `${x} ${y} ${width} ${height}`, inner: defs + groups, width, height }
}

/** A standalone SVG file of the chrome logo, `px` tall. */
export function chromeSvgFile(letters: 'W' | 'WAVI', id: string, px: number, edge?: number): string {
  const svg = chromeSvg(letters, id, edge ?? edgeFor(px * (WORD.height / (W_BOX.height + 2 * PAD))))
  const w = r((svg.width / svg.height) * px)
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${px}" viewBox="${svg.viewBox}">${svg.inner}</svg>\n`
}

/**
 * The plate (Figma Logo page, "G 反白牌", 2219:651): WAVI knocked out of a rounded plate, one path filled with
 * `currentColor` (evenodd), so the letters show whatever is behind it. Padding and corner are in wordmark units:
 * 5 × 3 px and a 3 px corner at a 20 px letter height (the sidebar draws it at 14).
 */
export const PLATE = { padX: 57.75, padY: 34.65, radius: 34.65 } as const

export function plateSvg(): { viewBox: string; d: string; width: number; height: number } {
  const { padX, padY, radius: k } = PLATE
  const x0 = -padX
  const y0 = -padY
  const x1 = WORD.width + padX
  const y1 = WORD.height + padY
  const rect =
    `M${r(x0 + k)} ${r(y0)} H${r(x1 - k)} A${k} ${k} 0 0 1 ${r(x1)} ${r(y0 + k)} V${r(y1 - k)} ` +
    `A${k} ${k} 0 0 1 ${r(x1 - k)} ${r(y1)} H${r(x0 + k)} A${k} ${k} 0 0 1 ${r(x0)} ${r(y1 - k)} V${r(y0 + k)} ` +
    `A${k} ${k} 0 0 1 ${r(x0 + k)} ${r(y0)} Z`
  const width = r(x1 - x0)
  const height = r(y1 - y0)
  return { viewBox: `${r(x0)} ${r(y0)} ${width} ${height}`, d: [rect, ...LETTERS].join(' '), width, height }
}

/** The tile behind the app icon's W: top to bottom. */
export const ICON_TILE = ['#14182a', '#05060a'] as const

/**
 * The app icon, 1024 px. `tile`: 'mac' draws Apple's macOS template (an 824 px rounded tile, 100 px margin, a hairline
 * edge); 'full' fills the square, for iOS, which masks the corners itself.
 */
export function iconSvg(tile: 'mac' | 'full'): string {
  const size = tile === 'mac' ? 824 : 1024
  const at = tile === 'mac' ? 100 : 0
  const w = chromeSvg('W', 'i')
  // The W is 420 px tall on the 824 tile (Figma master), centred; scaled the same on the full square.
  const scale = ((420 / W_BOX.height) * size) / 824
  const gw = W_BOX.width * scale
  const gh = W_BOX.height * scale
  const gx = at + (size - gw) / 2
  const gy = at + (size - gh) / 2
  const rect = tile === 'mac' ? `rx="186"` : ''
  const edgeLine =
    tile === 'mac'
      ? `<rect x="101.5" y="101.5" width="821" height="821" rx="184.5" fill="none" stroke="#fff" stroke-opacity="0.08" stroke-width="3"/>`
      : ''
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n` +
    `  <!-- Written by src/renderer/ui/wavi-logo.test.ts (WAVI_WRITE_LOGO=1); do not edit. Figma: Logo page, V2 chrome master (2105:268). -->\n` +
    `  <defs><linearGradient id="tile" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${ICON_TILE[0]}"/><stop offset="1" stop-color="${ICON_TILE[1]}"/></linearGradient></defs>\n` +
    `  <rect x="${at}" y="${at}" width="${size}" height="${size}" ${rect} fill="url(#tile)"/>\n` +
    (edgeLine ? `  ${edgeLine}\n` : '') +
    `  <g transform="translate(${r(gx)} ${r(gy)}) scale(${r(scale * 1000) / 1000})">${w.inner}</g>\n` +
    `</svg>\n`
  )
}

/**
 * 合色 (Figma A1 · 4, "Logo 动画"; PRD F18): the blue, red and yellow copies fly in from three sides and lock onto the
 * letter, letter by letter; as they land the silver face comes up white-hot and settles, and the glow flares once.
 * Used by the boot screen (boot.js, via boot-logo.js), the welcome page's in-app entrance (mark-entrance.ts) and the
 * website's hero (site, CSS). Offsets are extra wordmark units at the start; times are ms from the letter's start.
 */
export const COMBINE = {
  fly: { blue: [-320, -90], red: [300, 70], yellow: [40, 190] },
  flyDuration: 600,
  letterStagger: 60,
  flyEase: 'cubic-bezier(0.16, 1, 0.3, 1)',
  /** The silver face fades in as the copies land, starting white-hot (brightness 3) and settling over `flash`. */
  silverAt: 480,
  silverFade: 120,
  flash: 280,
  /** The glow flares to full and settles back to its resting opacity. */
  glowAt: 520,
  glow: 420,
  /** While the app is still loading after that, the glow breathes between these opacities, once per `breathe`. */
  breathe: 1600,
  breatheFrom: 0.4,
  breatheTo: 0.7
} as const

/** One 合色 animation on one letter's layer: plain data, so the boot screen can play it from boot-logo.js too. */
export interface CombineTrack {
  layer: 'blue' | 'red' | 'yellow' | 'silver' | 'glow'
  keyframes: Record<string, string | number>[]
  options: { duration: number; delay: number; easing: string; fill: 'backwards' }
}

/** 合色 on one letter starting at `delay`: each coloured copy flies in, the face and the glow come up as they land. */
export function combineTracks(delay = 0): CombineTrack[] {
  const c = COMBINE
  const settle = 'cubic-bezier(0.33, 1, 0.68, 1)'
  const copies = (['blue', 'red', 'yellow'] as const).map(
    (layer): CombineTrack => ({
      layer,
      keyframes: [
        { opacity: 0, transform: `translate(${c.fly[layer][0]}px, ${c.fly[layer][1]}px)` },
        { opacity: 1, offset: 0.15 },
        { opacity: 1, transform: 'none' }
      ],
      options: { duration: c.flyDuration, delay, easing: c.flyEase, fill: 'backwards' }
    })
  )
  return [
    ...copies,
    {
      layer: 'silver',
      keyframes: [
        { opacity: 0, filter: 'brightness(3)' },
        { opacity: 1, filter: 'brightness(3)', offset: c.silverFade / c.flash },
        { opacity: 1, filter: 'brightness(1)' }
      ],
      options: { duration: c.flash, delay: delay + c.silverAt, easing: settle, fill: 'backwards' }
    },
    {
      // Ends on the glow's resting opacity, which the layer carries as an attribute once the animation is gone.
      layer: 'glow',
      keyframes: [{ opacity: 0 }, { opacity: 1, offset: 0.3 }, { opacity: CHROME.glowOpacity }],
      options: { duration: c.glow, delay: delay + c.glowAt, easing: settle, fill: 'backwards' }
    }
  ]
}

/** When the last letter has settled (ms). */
export const COMBINE_END = 3 * COMBINE.letterStagger + COMBINE.silverAt + COMBINE.flash

/** public/boot-logo.js: the wordmark and its timing for the boot screen, which runs before the app bundle. */
export function bootLogoScript(): string {
  const svg = chromeSvg('WAVI', 'wb')
  const markup = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${svg.viewBox}">${svg.inner}</svg>`
  const data = { markup, viewBox: [svg.width, svg.height], w: W_BOX, pad: PAD, combine: COMBINE, tracks: combineTracks(), end: COMBINE_END }
  return (
    `// Written by src/renderer/ui/wavi-logo.test.ts (WAVI_WRITE_LOGO=1); do not edit. The chrome wordmark and the\n` +
    `// combine timing for the boot screen (boot.js), which runs before the app bundle and so cannot import wavi-logo.ts.\n` +
    `window.__waviBootLogo = ${JSON.stringify(data)}\n`
  )
}

/**
 * The website's 合色 (site/src/styles/combine.css): the same timing as CSS animations on the hero's wordmark, which
 * runs once the reveal script adds `.in`. Before that, under html.js, the layers are hidden; without JavaScript the
 * wordmark is simply there.
 */
export function combineCss(): string {
  const c = COMBINE
  const at = 'html.js .hero-mark'
  const fly = (layer: 'blue' | 'red' | 'yellow') =>
    `@keyframes combine-${layer} {\n  from {\n    opacity: 0;\n    transform: translate(${c.fly[layer][0]}px, ${c.fly[layer][1]}px);\n  }\n` +
    `  15% {\n    opacity: 1;\n  }\n  to {\n    opacity: 1;\n    transform: none;\n  }\n}\n`
  const letters = [1, 2, 3].map((n) => `${at}.in [data-letter='${n}'] {\n  --n: ${n};\n}\n`).join('')
  return (
    `/* Written by src/renderer/ui/wavi-logo.test.ts (WAVI_WRITE_LOGO=1); do not edit. The hero wordmark's combine\n` +
    `   (wavi-logo.ts COMBINE; the app's boot screen plays the same). Units inside the SVG are the wordmark's own. */\n` +
    `${at}:not(.in) [data-layer] {\n  opacity: 0;\n}\n` +
    `${at}.in [data-letter] {\n  --d: calc(var(--n, 0) * ${c.letterStagger}ms);\n}\n` +
    letters +
    `${at}.in :is([data-layer='blue'], [data-layer='red'], [data-layer='yellow']) > path {\n  animation: ${c.flyDuration}ms ${c.flyEase} var(--d) both;\n}\n` +
    (['blue', 'red', 'yellow'] as const).map((l) => `${at}.in [data-layer='${l}'] > path {\n  animation-name: combine-${l};\n}\n`).join('') +
    `${at}.in [data-layer='silver'] {\n  animation: combine-silver ${c.flash}ms cubic-bezier(0.33, 1, 0.68, 1) calc(var(--d) + ${c.silverAt}ms) both;\n}\n` +
    `${at}.in [data-layer='glow'] {\n  animation: combine-glow ${c.glow}ms cubic-bezier(0.33, 1, 0.68, 1) calc(var(--d) + ${c.glowAt}ms) both;\n}\n` +
    fly('blue') +
    fly('red') +
    fly('yellow') +
    `@keyframes combine-silver {\n  from {\n    opacity: 0;\n    filter: brightness(3);\n  }\n  ${Math.round((c.silverFade / c.flash) * 100)}% {\n    opacity: 1;\n    filter: brightness(3);\n  }\n  to {\n    opacity: 1;\n    filter: brightness(1);\n  }\n}\n` +
    `@keyframes combine-glow {\n  from {\n    opacity: 0;\n  }\n  30% {\n    opacity: 1;\n  }\n  to {\n    opacity: ${CHROME.glowOpacity};\n  }\n}\n` +
    `@media (prefers-reduced-motion: reduce) {\n  ${at} :is([data-layer], [data-layer] > path) {\n    animation: none !important;\n  }\n` +
    `  ${at} {\n    opacity: 0;\n    transition: opacity 200ms linear;\n  }\n  ${at}.in {\n    opacity: 1;\n  }\n}\n`
  )
}
