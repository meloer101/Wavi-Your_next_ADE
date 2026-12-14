// Wavi's boot screen (PRD F18 · Figma 124): from the window's first frame until React has drawn the shell.
// A classic script outside the app bundle (index.html), so it runs while that bundle is still loading. It
//  - sets <html data-theme> from the theme mirror (renderer/theme.ts), so the first frame has the right colours;
//  - draws the content card where the welcome page last measured it (the layout mirror, app-shell/boot.ts), and on it
//    the chrome WAVI (boot-logo.js, written from ui/wavi-logo.ts) coming together on the greeting's row (合色:
//    the coloured copies fly in and lock on, the face comes up white-hot, the glow flares, then breathes while loading);
//  - hands over through window.__waviBoot.claim (app-shell/boot.ts): to the welcome page, for which A, V and I step out
//    to the right and the W is handed on to settle beside the greeting (app-shell/mark-entrance.ts), or 'away' when a
//    session is shown, where the wordmark fades where it is.
// Every letter's layers are separate HTML boxes and only their transform, opacity and filter animate (Web Animations),
// so the compositor carries it while the bundle runs (inside one SVG the same animations ran on the busy main thread).
// The timeline waits for the window to be on screen (main/windows.ts calls window.__waviBoot.start once it shows it).
;(() => {
  const THEME_KEY = 'tr.theme.boot'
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
  // The window is opaque (PRD v1.263); the colours in tokens.css hang off this attribute.
  document.documentElement.dataset.material = 'solid'

  let layout = null
  try {
    layout = JSON.parse(read(LAYOUT_KEY) ?? 'null')
  } catch {
    layout = null
  }
  const valid = layout && ['left', 'top', 'right', 'bottom', 'anchorY'].every((k) => Number.isFinite(layout[k]))
  // Without a mirror: the default sidebar (264, floating 8 in) and the card GAP after it; the card sits GAP in from the window's other edges (Figma 75).
  // A mirror saved before Figma 75 has the card flush with the window's top, right and bottom: it sits GAP in from them now.
  const inset = valid
    ? { ...layout, top: Math.max(layout.top, GAP), right: Math.max(layout.right, GAP), bottom: Math.max(layout.bottom, GAP) }
    : { left: 278, top: GAP, right: GAP, bottom: GAP }
  const card = { left: inset.left, top: inset.top, right: innerWidth - inset.right, bottom: innerHeight - inset.bottom }
  const ax = (card.left + card.right) / 2
  const ay = valid ? card.top + layout.anchorY : (card.top + card.bottom) / 2 - 60

  const style = document.createElement('style')
  style.textContent = `
#wavi-boot { position: fixed; inset: 0; z-index: 2147483000; pointer-events: none; background: var(--glass-shell-color); }
#wavi-boot .card { position: absolute; background: var(--bg-app); box-shadow: var(--card-edge), var(--card-shadow); }
#wavi-boot .logo { position: absolute; transform: translate(-50%, -50%); }
#wavi-boot .logo div { position: absolute; inset: 0; }
#wavi-boot .logo > div div { will-change: transform, opacity; }
#wavi-boot .logo svg { position: absolute; display: block; width: 100%; height: 100%; overflow: visible; }`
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
  /** The wordmark: its box (px), one box per letter and how many px one wordmark unit is. */
  let mark = null
  /** Every animation of the combine, held at its first frame until start(). */
  const animations = []
  if (!reduce && logo) {
    const [vw, vh] = logo.viewBox
    const scale = WIDTH / (vw - 2 * logo.pad)
    const box = document.createElement('div')
    box.className = 'logo'
    // Centred on the anchor; the card's centre follows the window if it changes size while this is up.
    const x = valid ? `calc(${inset.left}px + (100vw - ${inset.left + inset.right}px) / 2)` : `${ax}px`
    box.style.cssText = `left:${x};top:${ay}px;width:${vw * scale}px;height:${vh * scale}px`
    el.appendChild(box)
    mark = { box, letters: split(box), scale }
    combine(scale)
  }
  document.body.appendChild(el)

  /**
   * The wordmark's one SVG (boot-logo.js) as one HTML box per letter holding one box per layer, each with an SVG of
   * that layer alone over the whole viewBox, so the layers sit exactly where they sat in the one SVG. The gradients and
   * the glow's blur stay in a shared <defs>. The glow's SVG sits in one more box, which flashes while its layer box
   * breathes: one opacity animation per element, and none inside a box that starts at opacity 0, or the compositor
   * runs neither.
   */
  function split(box) {
    const source = new DOMParser().parseFromString(logo.markup, 'image/svg+xml').documentElement
    const viewBox = source.getAttribute('viewBox')
    const ns = 'http://www.w3.org/2000/svg'
    const defs = document.createElementNS(ns, 'svg')
    defs.setAttribute('width', '0')
    defs.setAttribute('height', '0')
    defs.appendChild(document.importNode(source.querySelector('defs'), true))
    box.appendChild(defs)
    return Array.from(source.querySelectorAll('[data-letter]'), (letter) => {
      const letterEl = document.createElement('div')
      for (const layer of letter.children) {
        const layerEl = document.createElement('div')
        layerEl.dataset.layer = layer.dataset.layer
        const svg = document.createElementNS(ns, 'svg')
        svg.setAttribute('viewBox', viewBox)
        const g = document.importNode(layer, true)
        // The glow's resting opacity is animated on its box now; left on the group too it would apply twice.
        g.removeAttribute('opacity')
        svg.appendChild(g)
        if (layer.dataset.layer === 'glow') {
          const flash = document.createElement('div')
          flash.appendChild(svg)
          layerEl.appendChild(flash)
        } else {
          layerEl.appendChild(svg)
        }
        letterEl.appendChild(layerEl)
      }
      box.appendChild(letterEl)
      return letterEl
    })
  }

  /**
   * 合色, letter by letter: the tracks are wavi-logo.ts combineTracks (via boot-logo.js), the same the welcome page
   * plays, with the coloured copies' flights in px. Only the glow differs: here it holds and then breathes while the
   * app is still loading. Every animation is created paused at its first frame; start() plays them.
   */
  function combine(scale) {
    const c = logo.combine
    const add = (target, keyframes, options) => {
      const a = target.animate(keyframes, options)
      a.pause()
      animations.push(a)
    }
    mark.letters.forEach((letter, i) => {
      const delay = i * c.letterStagger
      for (const t of logo.tracks) {
        const target = letter.querySelector(`[data-layer="${t.layer}"]`)
        const options = { ...t.options, delay: t.options.delay + delay }
        const fly = c.fly[t.layer]
        const keyframes = fly
          ? t.keyframes.map((k) => (k.transform && k.transform !== 'none' ? { ...k, transform: `translate(${fly[0] * scale}px, ${fly[1] * scale}px)` } : k))
          : t.keyframes
        if (t.layer !== 'glow') {
          add(target, keyframes, options)
          continue
        }
        const held = keyframes.map((k, n) => (n === keyframes.length - 1 ? { ...k, opacity: c.breatheTo } : k))
        add(target.firstElementChild, held, { ...options, fill: 'both' })
        // Relative to the held opacity: together they breathe between breatheTo and breatheFrom.
        add(target, [{ opacity: 1 }, { opacity: c.breatheFrom / c.breatheTo }], {
          duration: c.breathe / 2,
          delay: options.delay + options.duration,
          direction: 'alternate',
          iterations: Infinity,
          easing: 'ease-in-out'
        })
      }
    })
  }

  /** When the combine started playing: null until the window is on screen (or React claims first). */
  let started = null
  /** Plays the combine from its first frame. */
  function start() {
    if (started !== null) return
    started = performance.now()
    for (const a of animations) a.play()
  }
  /** Ms until the wordmark has formed, starting it if it has not started yet. */
  const untilFormed = () => {
    start()
    return Math.max(0, started + logo.end - performance.now())
  }
  let claimed = false
  /** A claim still waiting for the wordmark to form. */
  let pending = null
  const remove = () => el.remove()
  const fadeOut = (ms) => el.animate([{ opacity: 1 }, { opacity: 0 }], { duration: ms, fill: 'forwards' }).finished.then(remove, remove)

  /** A, V and I step out to the right (Figma 124 ④), and the W's box (px) is what the welcome page carries on from. */
  function leaveW() {
    const exits = mark.letters.slice(1).map(
      (letter, i) =>
        letter.animate([{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'translate(24px, 0)' }], {
          duration: 160,
          delay: i * 40,
          easing: 'cubic-bezier(0.33, 1, 0.68, 1)',
          fill: 'forwards'
        }).finished
    )
    return Promise.all(exits).then(
      () => {
        const r = mark.box.getBoundingClientRect()
        // The W's own box: its letter plus the padding, from the wordmark's left edge.
        const w = (logo.w.width + 2 * logo.pad) * mark.scale
        return { x: r.left + w / 2, y: r.top + r.height / 2, size: w }
      },
      () => null
    )
  }

  /** The wordmark finishes forming over the boot card, then everything fades; resolves with null. */
  function fadeWhenFormed(target) {
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        pending = null
        fadeOut(220)
        resolve(null)
      }, untilFormed())
      pending = { target, timer, resolve }
    })
  }

  /**
   * React takes over. 'welcome': the shell shows through, the wordmark finishes forming at `anchor` (viewport px), A, V
   * and I step out, and the promise resolves with the W's pose for the welcome page to carry on from. 'away' (a session
   * is on screen): the wordmark finishes forming over its card, then everything fades. Null when there is nothing to
   * hand over (claimed already, or reduced motion). 'away' while a 'welcome' claim waits (the welcome page went away
   * first: a session was picked) gives that claim null, covers the session again and finishes like 'away': the combine
   * always plays to the end (PRD v1.296).
   */
  function claim(target, anchor) {
    if (pending?.target === 'welcome' && target === 'away') {
      clearTimeout(pending.timer)
      pending.resolve(null)
      pending = null
      el.style.background = ''
      el.insertBefore(cardEl, el.firstChild)
      return fadeWhenFormed(target)
    }
    if (claimed) return Promise.resolve(null)
    claimed = true
    clearTimeout(giveUp)
    if (!mark) {
      fadeOut(160)
      return Promise.resolve(null)
    }
    if (target !== 'welcome') return fadeWhenFormed(target)
    // React's own shell and card are in place by now, with the welcome page held hidden until it takes the W.
    cardEl.remove()
    el.style.background = 'transparent'
    if (anchor) {
      // React measured the greeting's row: the wordmark glides there, from wherever it is now (the window may have
      // changed size since it was placed).
      const r = mark.box.getBoundingClientRect()
      const dx = anchor.x - (r.left + r.width / 2)
      const dy = anchor.y - (r.top + r.height / 2)
      if (dx || dy) mark.box.animate([{ translate: '0 0' }, { translate: `${dx}px ${dy}px` }], { duration: 360, easing: 'cubic-bezier(0.33, 1, 0.68, 1)', fill: 'forwards' })
    }
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        pending = null
        void leaveW().then((pose) => {
          fadeOut(220)
          resolve(pose)
        })
      }, untilFormed())
      pending = { target, timer, resolve }
    })
  }

  // Nothing took over (the page failed to start): don't leave the wordmark up.
  const giveUp = setTimeout(() => claim('away'), 8000)
  window.__waviBoot = { claim, start }
})()
