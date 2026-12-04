/* The drawings on the page. Each `.x` box holds one drawing, or a pair with named tabs that take turns (one full pass each) and can
   be clicked or moved with the arrow keys. A drawing plays only while at least 30 % of its stage is in view and stops when it leaves.
   Astro renders the box with its still (`.poster`, shown without JavaScript and with reduced motion); the still goes away when the
   drawing first starts and comes back when the visitor turns reduced motion on (`stopStages`). The live drawing is hidden from
   assistive technology; the still's alt text stays on the stage as an image label.
   `?still` is the design capture mode: it plays each drawing to a chosen frame, then freezes everything in place. */
import { EXP as registry, Run, STOP, stage } from './core.js'
import './drawings'

interface Drawing {
  /** Drawn on the 1280×768 canvas instead of 1000×600. */
  big?: boolean
  /** Seconds one pass takes: the tab's progress line fills over this. */
  dur?: number
  play(cv: HTMLElement, run: Run): Promise<void>
}
const EXP = registry as unknown as Record<string, Drawing>

const STILL = new URLSearchParams(location.search).has('still')
const STILL_AT: Record<string, number> = { PA1: 15000, PB1: 14500, PC2: 9000, PK2: 9000, PD2: 17000, PF3: 9000, E3: 14000, PG1: 12500, PH2: 24000 }

interface Box {
  /** Start watching the stage. */
  enable(): void
  /** Stop the drawing, stop watching, and put the still back. */
  disable(): void
}

function drawingBox(box: HTMLElement, ids: string[]): Box {
  const st = box.querySelector<HTMLElement>('.stage')!
  const poster = st.querySelector<HTMLElement>('.poster')
  const alt = poster?.querySelector('img')?.alt ?? ''
  const cv = stage(st) as HTMLElement
  cv.setAttribute('aria-hidden', 'true')
  const tabs = [...box.querySelectorAll<HTMLButtonElement>('[role=tab]')]
  const lines = new Map(tabs.map((t) => [t.dataset.id!, t.querySelector<HTMLElement>('i')!]))
  let cur = ids[0]!
  let gen = 0
  let run: Run | null = null
  let visible = false
  let t0 = 0
  let raf = 0
  let altEl: HTMLElement | null = null
  const size = (): void => {
    cv.dataset.size = EXP[cur]!.big ? 'l' : ''
    st.style.setProperty('--k', String(st.clientWidth / cv.offsetWidth))
  }
  const mark = (): void => {
    for (const t of tabs) {
      const on = t.dataset.id === cur
      t.setAttribute('aria-selected', String(on))
      t.tabIndex = on ? 0 : -1
      lines.get(t.dataset.id!)!.style.transform = 'scaleX(0)'
    }
    if (tabs.length) st.setAttribute('aria-labelledby', `tab-${cur}`)
  }
  const tick = (): void => {
    const line = lines.get(cur)
    if (line) line.style.transform = `scaleX(${Math.min(0.96, (performance.now() - t0) / ((EXP[cur]!.dur || 20) * 1000))})`
    raf = requestAnimationFrame(tick)
  }
  const start = async (): Promise<void> => {
    const my = ++gen
    run?.stop()
    if (poster?.isConnected) {
      poster.remove()
      altEl = document.createElement('div')
      altEl.className = 'altimg'
      altEl.setAttribute('role', 'img')
      altEl.setAttribute('aria-label', alt)
      st.appendChild(altEl)
    }
    size()
    mark()
    cancelAnimationFrame(raf)
    t0 = performance.now()
    if (ids.length > 1) tick()
    while (my === gen) {
      run?.stop() // the previous pass's timers and listeners end with it
      run = new Run(cv)
      cv.replaceChildren()
      try {
        await EXP[cur]!.play(cv, run)
      } catch (e) {
        if (e !== STOP) console.error(cur, e)
        return
      }
      if (my !== gen) return
      if (ids.length > 1) {
        cur = ids[(ids.indexOf(cur) + 1) % ids.length]!
        return start()
      }
    }
  }
  const pick = (id: string): void => {
    if (id !== cur || !visible) {
      cur = id
      void start()
    }
  }
  tabs.forEach((t, i) => {
    t.addEventListener('click', () => pick(t.dataset.id!))
    t.addEventListener('keydown', (e) => {
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return
      e.preventDefault()
      const next = tabs[(i + (e.key === 'ArrowRight' ? 1 : tabs.length - 1)) % tabs.length]!
      next.focus()
      pick(next.dataset.id!)
    })
  })
  addEventListener('resize', size)
  const observer = new IntersectionObserver(
    ([e]) => {
      if (e!.isIntersecting && !visible) {
        visible = true
        void start()
      } else if (!e!.isIntersecting && visible) {
        visible = false
        gen++
        run?.stop()
        cancelAnimationFrame(raf)
      }
    },
    { threshold: 0.3 }
  )
  if (STILL) {
    visible = true
    void start()
    setTimeout(() => {
      gen++
      cancelAnimationFrame(raf)
      run?.timers.forEach(clearTimeout)
      run?.anims.forEach((x: Animation) => {
        try {
          x.pause()
        } catch {
          /* already finished */
        }
      })
      cv.getAnimations({ subtree: true }).forEach((x) => x.pause())
      cv.querySelectorAll('.ghost').forEach((g) => g.remove())
      box.dataset.frozen = '1'
    }, STILL_AT[ids[0]!] ?? 12000)
    return { enable() {}, disable() {} }
  }
  return {
    enable: () => observer.observe(st),
    disable: () => {
      observer.disconnect()
      visible = false
      gen++
      run?.stop()
      cancelAnimationFrame(raf)
      cv.replaceChildren()
      altEl?.remove()
      altEl = null
      if (poster && !poster.isConnected) st.prepend(poster)
      cur = ids[0]!
      mark()
    }
  }
}

let boxes: Box[] | null = null

/** Start the drawings (the first call builds them; later calls start them again after `stopStages`). */
export function initStages(): void {
  if (STILL) document.documentElement.classList.add('still')
  boxes ??= [...document.querySelectorAll<HTMLElement>('.x[data-x]')].flatMap((box) => {
    const ids = (box.dataset.x ?? '').split(',').filter((id) => EXP[id])
    return ids.length ? [drawingBox(box, ids)] : []
  })
  for (const b of boxes) b.enable()
  document.documentElement.classList.add('drawn')
}

/** Stop every drawing and show the stills (the visitor turned reduced motion on). */
export function stopStages(): void {
  document.documentElement.classList.remove('drawn')
  for (const b of boxes ?? []) b.disable()
}
