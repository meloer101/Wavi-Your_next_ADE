import { MARK, markUrl } from './marks.js'
/* Shared pieces for the explorations: a cancellable run, travel along paths, the ghost cursor, drawn app parts. */
export const STOP = Symbol('stop')
export const EASE = 'cubic-bezier(.2,.7,.2,1)'
export const SPRING = 'cubic-bezier(.34,1.45,.5,1)'
export const EXP = {}

export const h = (html) => { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstElementChild }
export const mk = (k, s = 14, cls = '') => `<svg class="mk ${cls}" width="${s}" height="${s}" viewBox="0 0 24 24" fill="currentColor">${(MARK[k] || []).map(d => `<path fill-rule="evenodd" d="${d}"/>`).join('')}</svg>`
export const chromeImg = (k, s) => `<img class="cm" src="${markUrl(k)}" alt="" style="width:${s}px;height:${s}px">`
export const LETTER = { droid: 'D', crush: 'C', auggie: 'A' }
export const markOr = (k, s) => MARK[k] ? mk(k, s) : `<b style="position:static;font:600 ${s}px/1 var(--ui)">${LETTER[k] || '>'}</b>`
export const ICON = {
  up: 'M207.39,115.06A8,8,0,0,1,200,120H136v96a8,8,0,0,1-16,0V120H56a8,8,0,0,1-5.66-13.66l72-72a8,8,0,0,1,11.32,0l72,72A8,8,0,0,1,207.39,115.06Z',
  down: 'M216.49,104.49l-80,80a12,12,0,0,1-17,0l-80-80a12,12,0,0,1,17-17L128,159l71.51-71.52a12,12,0,0,1,17,17Z',
  branch: 'M232,64a32,32,0,1,0-40,31v17a8,8,0,0,1-8,8H96a23.84,23.84,0,0,0-8,1.38V95a32,32,0,1,0-16,0v66a32,32,0,1,0,16,0V144a8,8,0,0,1,8-8h88a24,24,0,0,0,24-24V95A32.06,32.06,0,0,0,232,64ZM64,64A16,16,0,1,1,80,80,16,16,0,0,1,64,64ZM96,192a16,16,0,1,1-16-16A16,16,0,0,1,96,192Z',
  folder: 'M216,72H131.31L104,44.69A15.88,15.88,0,0,0,92.69,40H40A16,16,0,0,0,24,56V200.62A15.41,15.41,0,0,0,39.39,216h177.5A15.13,15.13,0,0,0,232,200.89V88A16,16,0,0,0,216,72ZM40,56H92.69l16,16H40Z',
  board: 'M120,56v48a16,16,0,0,1-16,16H56a16,16,0,0,1-16-16V56A16,16,0,0,1,56,40h48A16,16,0,0,1,120,56Zm80-16H152a16,16,0,0,0-16,16v48a16,16,0,0,0,16,16h48a16,16,0,0,0,16-16V56A16,16,0,0,0,200,40Zm-96,96H56a16,16,0,0,0-16,16v48a16,16,0,0,0,16,16h48a16,16,0,0,0,16-16V152A16,16,0,0,0,104,136Zm96,0H152a16,16,0,0,0-16,16v48a16,16,0,0,0,16,16h48a16,16,0,0,0,16-16V152A16,16,0,0,0,200,136Z',
  search: 'M168,112a56,56,0,1,1-56-56A56,56,0,0,1,168,112Zm61.66,117.66a8,8,0,0,1-11.32,0l-50.06-50.07a88,88,0,1,1,11.32-11.31l50.06,50.06A8,8,0,0,1,229.66,229.66ZM112,184a72,72,0,1,0-72-72A72.08,72.08,0,0,0,112,184Z',
  split: 'M229.66,189.66l-32,32a8,8,0,0,1-11.32,0l-32-32A8,8,0,0,1,160,176h24V139.31l-56-56-56,56V176H96a8,8,0,0,1,5.66,13.66l-32,32a8,8,0,0,1-11.32,0l-32-32A8,8,0,0,1,32,176H56V136a8,8,0,0,1,2.34-5.66L120,68.69V24a8,8,0,0,1,16,0V68.69l61.66,61.65A8,8,0,0,1,200,136v40h24a8,8,0,0,1,5.66,13.66Z',
  undo: 'M232,144a64.07,64.07,0,0,1-64,64H80a8,8,0,0,1,0-16h88a48,48,0,0,0,0-96H51.31l34.35,34.34a8,8,0,0,1-11.32,11.32l-48-48a8,8,0,0,1,0-11.32l48-48A8,8,0,0,1,85.66,45.66L51.31,80H168A64.07,64.07,0,0,1,232,144Z',
  pr: 'M104,64A32,32,0,1,0,64,95v66a32,32,0,1,0,16,0V95A32.06,32.06,0,0,0,104,64ZM72,208a16,16,0,1,1,16-16A16,16,0,0,1,72,208Zm136-47V110.63a23.85,23.85,0,0,0-7-17L163.31,56H192a8,8,0,0,0,0-16H144a8,8,0,0,0-8,8V96a8,8,0,0,0,16,0V67.31L189.66,105a8,8,0,0,1,2.34,5.66V161a32,32,0,1,0,16,0Z',
}
export const ic = (k, s = 14, extra = '') => `<svg width="${s}" height="${s}" viewBox="0 0 256 256" fill="currentColor" ${extra}><path d="${ICON[k]}"/></svg>`
export const GHOST = `<svg class="ghost" viewBox="0 0 24 24"><path d="M5 2.5v17.2l4.6-4.3 2.9 6.6 3-1.3-2.9-6.5h6.3z" fill="#fff" stroke="#000" stroke-width="1.2" stroke-linejoin="round"/></svg>`

export class Run {
  constructor(cv) { this.cv = cv; this.alive = true; this.anims = []; this.timers = new Set(); this.cleanups = [] }
  check() { if (!this.alive) throw STOP }
  wait(ms) { return new Promise((res, rej) => { const t = setTimeout(() => { this.timers.delete(t); if (this.alive) res(); else rej(STOP) }, ms); this.timers.add(t) }) }
  anim(el, kf, o = {}) {
    const a = el.animate(kf, { duration: 520, easing: EASE, fill: 'forwards', ...o }); this.anims.push(a)
    return a.finished.then(() => { if (!this.alive) throw STOP }, () => { throw STOP })
  }
  /** fire and forget */
  fx(el, kf, o = {}) { this.anim(el, kf, o).catch(() => {}) }
  every(ms, f) { const t = setInterval(() => this.alive && f(), ms); this.cleanups.push(() => clearInterval(t)) }
  on(el, ev, f, opt) { el.addEventListener(ev, f, opt); this.cleanups.push(() => el.removeEventListener(ev, f, opt)) }
  stop() { this.alive = false; this.timers.forEach(clearTimeout); this.anims.forEach(a => { try { a.cancel() } catch { /* already finished */ } }); this.cleanups.forEach(f => f()) }
  add(html, parent = this.cv) { const el = typeof html === 'string' ? h(html) : html; parent.appendChild(el); return el }
  svg(paths = '') { const W = this.cv.offsetWidth, H = this.cv.offsetHeight; const s = this.add(`<svg class="ov" viewBox="0 0 ${W} ${H}" style="width:${W}px;height:${H}px">${paths}</svg>`); return s }
  path(svg, d, attrs = '') { svg.insertAdjacentHTML('beforeend', `<path d="${d}" fill="none" ${attrs}/>`); return svg.lastElementChild }
  draw(path, dur = 600, o = {}) { const L = path.getTotalLength(); path.style.strokeDasharray = `${L} ${L}`; return this.anim(path, [{ strokeDashoffset: L }, { strokeDashoffset: 0 }], { duration: dur, ...o }) }
  /** move an element's centre along an svg path (same 1000×600 coordinates) */
  travel(el, path, dur = 900, rev = false) {
    const L = path.getTotalLength()
    return new Promise((res, rej) => {
      const t0 = performance.now()
      const step = (now) => {
        if (!this.alive) return rej(STOP)
        const p = Math.min(1, (now - t0) / dur), e = p < .5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2
        const pt = path.getPointAtLength(L * (rev ? 1 - e : e))
        el.style.transform = `translate(${pt.x}px,${pt.y}px) translate(-50%,-50%)`
        if (p < 1) requestAnimationFrame(step); else res()
      }
      requestAnimationFrame(step)
    })
  }
  /** design-px centre of an element inside the canvas */
  at(el) { const c = this.cv.getBoundingClientRect(), r = el.getBoundingClientRect(), k = c.width / this.cv.offsetWidth; return { x: (r.left - c.left + r.width / 2) / k, y: (r.top - c.top + r.height / 2) / k, w: r.width / k, h: r.height / k, l: (r.left - c.left) / k, t: (r.top - c.top) / k } }
  /** the visitor may do it; if they don't within `ms`, the ghost cursor does. Resolves 'you' or 'ghost'. */
  async act(target, { ms = 1800, key = null } = {}) {
    target.classList.add('hot')
    const you = new Promise(res => {
      this.on(target, 'pointerdown', () => res('you'))
      if (key) this.on(window, 'keydown', (e) => { if (e.key.toLowerCase() === key) { e.preventDefault(); res('you') } })
    })
    let settled = false
    const ghost = this.wait(ms).then(async () => {
      if (settled) return 'you'
      const g = this.ghostEl || (this.ghostEl = this.add(GHOST))
      const p = this.at(target)
      const from = this.ghostAt || { x: p.x + 160, y: p.y + 120 }
      await this.anim(g, [{ transform: `translate(${from.x}px,${from.y}px)` }, { transform: `translate(${p.x}px,${p.y}px)` }], { duration: 700 })
      this.ghostAt = p
      const ring = this.add(`<div style="left:${p.x - 18}px;top:${p.y - 18}px;width:36px;height:36px;border-radius:50%;border:2px solid #fff;z-index:49;pointer-events:none"></div>`)
      this.fx(ring, [{ opacity: .9, transform: 'scale(.3)' }, { opacity: 0, transform: 'scale(1.4)' }], { duration: 460 })
      await this.anim(g, [{ transform: `translate(${p.x}px,${p.y}px) scale(1)` }, { transform: `translate(${p.x}px,${p.y}px) scale(.8)` }, { transform: `translate(${p.x}px,${p.y}px) scale(1)` }], { duration: 220 })
      return 'ghost'
    })
    const who = await Promise.race([you, ghost])
    settled = true
    this.check()
    target.classList.remove('hot')
    return who
  }
  /** ghost presses a key: draw a keycap */
  async press(label, x, y, key) {
    const cap = this.add(`<div style="left:${x}px;top:${y}px;display:flex;gap:6px;z-index:60">${label.map(l => `<span class="kbd" style="position:static">${l}</span>`).join('')}</div>`)
    this.fx(cap, [{ opacity: 0, transform: 'translateY(8px)' }, { opacity: 1, transform: 'none' }], { duration: 300 })
    let who = 'ghost'
    const you = new Promise(res => this.on(window, 'keydown', (e) => { if (e.key.toLowerCase() === key) { e.preventDefault(); who = 'you'; res() } }))
    await Promise.race([you, this.wait(1300)]); this.check()
    for (const k of cap.children) this.fx(k, [{ transform: 'translateY(0)', boxShadow: '0 3px 0 #000' }, { transform: 'translateY(3px)', boxShadow: '0 0 0 #000' }, { transform: 'translateY(0)', boxShadow: '0 3px 0 #000' }], { duration: 260 })
    await this.wait(320)
    this.fx(cap, [{ opacity: 1 }, { opacity: 0 }], { duration: 300, delay: 300 })
    return who
  }
}

/* drawn window pieces */
export const NAV = [['folder', 'Open project…'], ['search', 'Jump to…'], ['board', 'Board']]
export function windowShell(run, { nav = true } = {}) {
  const w = run.add(`<div class="win"><div class="lights"><i></i><i></i><i></i></div><div class="side"></div><div class="main"></div></div>`)
  const side = w.querySelector('.side')
  if (nav) NAV.forEach(([k, s], i) => side.insertAdjacentHTML('beforeend', `<div class="nv" style="top:${4 + i * 28}px">${ic(k, 14)}${s}</div>`))
  return { w, side, main: w.querySelector('.main') }
}
export function sessionRow({ t, b, agent, st = 'running', sel = false, top = 0, word }) {
  return `<div class="row ${sel ? 'sel' : ''} ${st === 'need' ? 'need' : ''}" style="top:${top}px"><span class="g ${st}"></span><span class="t">${t}</span><span class="b">${word || b}</span>${MARK[agent] ? mk(agent, 13) : `<b class="mk" style="font:600 12px var(--ui)">${LETTER[agent] || ''}</b>`}</div>`
}
export function stage(el) {
  const cv = h('<div class="cv"></div>'); el.appendChild(cv)
  const ro = new ResizeObserver(() => el.style.setProperty('--k', el.clientWidth / cv.offsetWidth)); ro.observe(el)
  return cv
}
