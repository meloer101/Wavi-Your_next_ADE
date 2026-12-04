/* The drawings on the page. Each `.x` box holds one drawing, or a pair with named tabs that take turns (one full pass each) and can
   be clicked. A drawing plays only while at least 30 % of its stage is in view and stops when it leaves. Astro renders the box with
   its still (`.poster`, shown without JavaScript and with reduced motion); the still goes away when the drawing first starts.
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

function drawingBox(box: HTMLElement, ids: string[]): void {
  const st = box.querySelector<HTMLElement>('.stage')
  if (!st) return
  const cv = stage(st) as HTMLElement
  const tabs = [...box.querySelectorAll<HTMLButtonElement>('[role=tab]')]
  let cur = ids[0]!
  let gen = 0
  let run: Run | null = null
  let visible = false
  let t0 = 0
  let raf = 0
  const size = (): void => {
    cv.dataset.size = EXP[cur]!.big ? 'l' : ''
    st.style.setProperty('--k', String(st.clientWidth / cv.offsetWidth))
  }
  const mark = (): void => {
    for (const t of tabs) {
      t.setAttribute('aria-selected', String(t.dataset.id === cur))
      t.querySelector('i')!.style.transform = 'scaleX(0)'
    }
  }
  const tick = (): void => {
    const line = box.querySelector<HTMLElement>(`[role=tab][data-id="${cur}"] i`)
    if (line) line.style.transform = `scaleX(${Math.min(0.96, (performance.now() - t0) / ((EXP[cur]!.dur || 20) * 1000))})`
    raf = requestAnimationFrame(tick)
  }
  const start = async (): Promise<void> => {
    const my = ++gen
    run?.stop()
    box.querySelector('.poster')?.remove()
    size()
    mark()
    cancelAnimationFrame(raf)
    t0 = performance.now()
    if (ids.length > 1) tick()
    while (my === gen) {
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
  for (const t of tabs) {
    t.addEventListener('click', () => {
      if (t.dataset.id !== cur || !visible) {
        cur = t.dataset.id!
        void start()
      }
    })
  }
  addEventListener('resize', size)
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
    return
  }
  new IntersectionObserver(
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
  ).observe(st)
}

export function initStages(): void {
  if (STILL) document.documentElement.classList.add('still')
  for (const box of document.querySelectorAll<HTMLElement>('.x[data-x]')) {
    const ids = (box.dataset.x ?? '').split(',').filter((id) => EXP[id])
    if (ids.length) drawingBox(box, ids)
  }
}
