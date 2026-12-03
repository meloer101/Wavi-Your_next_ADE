// Wavi's boot screen (PRD F18 · Figma 124): from the window's first frame until React has drawn the shell.
// A classic script outside the app bundle (index.html), so it runs while that bundle is still loading. It
//  - sets <html data-theme> from the theme mirror (renderer/theme.ts), so the first frame has the right colours;
//  - draws the content card where the welcome page last measured it (the layout mirror, app-shell/boot.ts), and on it
//    the chrome WAVI (boot-logo.js, written from app-shell/wavi-logo.ts) coming together on the greeting's row (合色:
//    the coloured copies fly in and lock on, the face comes up white-hot, the glow flares, then breathes while loading);
//  - hands over through window.__waviBoot.claim (app-shell/boot.ts): to the welcome page, for which A, V and I step out
//    to the right and the W is handed on to settle beside the greeting (app-shell/mark-entrance.ts), or 'away' when a
//    session is shown, where the wordmark fades where it is.
// Only transform, opacity and filter animate (Web Animations), so the compositor carries it while the bundle runs.
;(() => {
  const THEME_KEY = 'tr.theme.boot'
  /** 实色 (PRD v1.139): the window is opaque from its first frame (mirrored by appearance/runtime.ts). */
  const MATERIAL_KEY = 'tr.material.boot'
  const LAYOUT_KEY = 'tr.boot.layout'
  /** The wordmark's letters span this many px (Figma 124: 107 px tall). */
  const WIDTH = 360
  /** The glass between the card and the window's top, right and bottom edges (= --card-gap). */
  const GAP = 6

  const read = (key) => {
    try {
      return localStorage.getItem(key)
    } catch {
      return null
    }
  }

  const pref = read(THEME_KEY)
  const light = pref === 'light' || (pref !== 'dark' && matchMedia('(prefers-color-scheme: light)').matches)
  document.documentElement.dataset.theme = light ? 'light' : 'dark'
  // 'solid' is 实色; 'solid+glass' is 实心玻璃 (appearance/runtime.ts), whose tokens hang off data-finish.
  const material = read(MATERIAL_KEY)
  if (material === 'solid' || material === 'solid+glass') document.documentElement.dataset.material = 'solid'
  if (material === 'solid+glass') document.documentElement.dataset.finish = 'glass'

  let layout = null
  try {
    layout = JSON.parse(read(LAYOUT_KEY) ?? 'null')
  } catch {
    layout = null
  }
  const valid = layout && ['left', 'top', 'right', 'bottom', 'anchorY'].every((k) => Number.isFinite(layout[k]))
  // Without a mirror: the default sidebar (264); the card sits GAP in from the window's other edges (Figma 75).
  // A mirror saved before Figma 75 has the card flush with the window's top, right and bottom: it sits GAP in from them now.
  const inset = valid
    ? { ...layout, top: Math.max(layout.top, GAP), right: Math.max(layout.right, GAP), bottom: Math.max(layout.bottom, GAP) }
    : { left: 264, top: GAP, right: GAP, bottom: GAP }
  const card = { left: inset.left, top: inset.top, right: innerWidth - inset.right, bottom: innerHeight - inset.bottom }
  let ax = (card.left + card.right) / 2
  let ay = valid ? card.top + layout.anchorY : (card.top + card.bottom) / 2 - 60

  const style = document.createElement('style')
  style.textContent = `
#wavi-boot { position: fixed; inset: 0; z-index: 2147483000; pointer-events: none; }
:root[data-material='solid'] #wavi-boot { background: var(--glass-shell-color); }
#wavi-boot .card { position: absolute; background: var(--bg-app); box-shadow: var(--card-edge), var(--card-shadow); }
#wavi-boot .logo { position: absolute; transform: translate(-50%, -50%); }
#wavi-boot .logo svg { display: block; width: 100%; height: 100%; overflow: visible; }`
  document.head.appendChild(style)

  const el = document.createElement('div')
  el.id = 'wavi-boot'
  el.setAttribute('aria-hidden', 'true')
  const cardEl = document.createElement('div')
  cardEl.className = 'card'
  // Insets, not a size: the window can still change size while this is up (restored to full screen, fitted to the screen).
  cardEl.style.cssText = `left:${inset.left}px;top:${inset.top}px;right:${inset.right}px;bottom:${inset.bottom}px;border-radius:var(--radius-window)`
  el.appendChild(cardEl)

  const logo = window.__waviBootLogo
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches
  /** The wordmark: its box (px), its <svg> and how many px one wordmark unit is. */
  let mark = null
  if (!reduce && logo) {
    const [vw, vh] = logo.viewBox
    const scale = WIDTH / (vw - 2 * logo.pad)
    const box = document.createElement('div')
    box.className = 'logo'
    // Centred on the anchor; the card's centre follows the window if it changes size while this is up.
    const x = valid ? `calc(${inset.left}px + (100vw - ${inset.left + inset.right}px) / 2)` : `${ax}px`
    box.style.cssText = `left:${x};top:${ay}px;width:${vw * scale}px;height:${vh * scale}px`
    box.innerHTML = logo.markup
    el.appendChild(box)
    mark = { box, svg: box.firstElementChild, scale }
    combine(mark.svg)
  }
  document.body.appendChild(el)

  /** 合色 (app-shell/mark-entrance.ts combineTracks, the same timing): letter by letter. */
  function combine(svg) {
    const c = logo.combine
    const letters = svg.querySelectorAll('[data-letter]')
    letters.forEach((letter, i) => {
      const delay = i * c.letterStagger
      for (const layer of ['blue', 'red', 'yellow']) {
        const [fx, fy] = c.fly[layer]
        letter.querySelector(`[data-layer="${layer}"] > path`).animate(
          [{ opacity: 0, transform: `translate(${fx}px, ${fy}px)` }, { opacity: 1, offset: 0.15 }, { opacity: 1, transform: 'none' }],
          { duration: c.flyDuration, delay, easing: c.flyEase, fill: 'backwards' }
        )
      }
      letter.querySelector('[data-layer="silver"]').animate(
        [{ opacity: 0, filter: 'brightness(3)' }, { opacity: 1, filter: 'brightness(3)', offset: c.silverFade / c.flash }, { opacity: 1, filter: 'brightness(1)' }],
        { duration: c.flash, delay: delay + c.silverAt, easing: 'cubic-bezier(0.33, 1, 0.68, 1)', fill: 'backwards' }
      )
      const glow = letter.querySelector('[data-layer="glow"]')
      glow.animate([{ opacity: 0 }, { opacity: 1, offset: 0.3 }, { opacity: c.breatheTo }], {
        duration: c.glow,
        delay: delay + c.glowAt,
        easing: 'cubic-bezier(0.33, 1, 0.68, 1)',
        fill: 'both'
      })
      // Still loading after that: the glow breathes until React takes over.
      glow.animate([{ opacity: c.breatheTo }, { opacity: c.breatheFrom }], {
        duration: c.breathe / 2,
        delay: delay + c.glowAt + c.glow,
        direction: 'alternate',
        iterations: Infinity,
        easing: 'ease-in-out'
      })
    })
  }

  const started = performance.now()
  let claimed = false
  /** A 'welcome' claim still waiting for the wordmark to form. */
  let pending = null
  const remove = () => el.remove()
  const fadeOut = (ms) => el.animate([{ opacity: 1 }, { opacity: 0 }], { duration: ms, fill: 'forwards' }).finished.then(remove, remove)

  /** A, V and I step out to the right (Figma 124 ④), and the W's box (px) is what the welcome page carries on from. */
  function leaveW() {
    const letters = mark.svg.querySelectorAll('[data-letter]')
    const step = 24 / mark.scale
    const exits = Array.from(letters)
      .slice(1)
      .map((letter, i) =>
        letter.animate([{ opacity: 1, transform: 'none' }, { opacity: 0, transform: `translate(${step}px, 0)` }], {
          duration: 160,
          delay: i * 40,
          easing: 'cubic-bezier(0.33, 1, 0.68, 1)',
          fill: 'forwards'
        }).finished
      )
    return Promise.all(exits).then(
      () => {
        const r = mark.svg.getBoundingClientRect()
        // The W's own box: its letter plus the padding, from the wordmark's left edge.
        const w = (logo.w.width + 2 * logo.pad) * mark.scale
        return { x: r.left + w / 2, y: r.top + r.height / 2, size: w, angle: 0 }
      },
      () => null
    )
  }

  /**
   * React takes over. 'welcome': the wordmark finishes forming at `anchor` (viewport px), A, V and I step out, and the
   * promise resolves with the W's pose for the welcome page to carry on from. 'away': the wordmark fades. Null when
   * there is nothing to hand over (claimed already, or reduced motion). 'away' while a 'welcome' claim waits (the
   * welcome page went away first) fades the wordmark and gives that claim null.
   */
  function claim(target, anchor) {
    if (pending && target === 'away') {
      clearTimeout(pending.timer)
      pending.resolve(null)
      pending = null
      fadeOut(160)
      return Promise.resolve(null)
    }
    if (claimed) return Promise.resolve(null)
    claimed = true
    clearTimeout(giveUp)
    // React's own card is in place by now.
    cardEl.remove()
    if (!mark || target !== 'welcome') {
      fadeOut(160)
      return Promise.resolve(null)
    }
    if (anchor) {
      // React measured the greeting's row: the wordmark glides there.
      const dx = anchor.x - ax
      const dy = anchor.y - ay
      ax = anchor.x
      ay = anchor.y
      if (dx || dy) mark.box.animate([{ translate: '0 0' }, { translate: `${dx}px ${dy}px` }], { duration: 360, easing: 'cubic-bezier(0.33, 1, 0.68, 1)', fill: 'forwards' })
    }
    const wait = Math.max(0, started + logo.end - performance.now())
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        pending = null
        void leaveW().then((pose) => {
          fadeOut(220)
          resolve(pose)
        })
      }, wait)
      pending = { timer, resolve }
    })
  }

  // Nothing took over (the page failed to start): don't leave the wordmark up.
  const giveUp = setTimeout(() => claim('away'), 8000)
  window.__waviBoot = { claim }
})()
