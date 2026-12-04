import { EXP } from './core.js'
import { wv } from './shell.js'

/* Formal f5: PG1 (quit, the
   sessions keep running, reopen and every session is where it got to). Windows come from shell.js (wv.*); labels are
   the app's `en` messages (git-actions/run.ts, shared/git-button.ts, session-header/GitButton.tsx). */
;(() => {
  if (document.getElementById('f-5')) return
  document.head.insertAdjacentHTML('beforeend', `<style id="f-5">
/* PG1: Dock and the sessions outside the window */
.f5-dock{border-radius:22px;background:#ffffff12;box-shadow:inset 0 0 0 1px #ffffff1f,inset 0 1px 0 #ffffff1a,0 20px 40px -16px #000;backdrop-filter:blur(14px)}
.f5-dock>*{position:absolute}
.f5-app{width:54px;height:54px;border-radius:13px;background:linear-gradient(#26262c,#141418);box-shadow:inset 0 0 0 1px #ffffff14}
.f5-app svg{width:54px;height:54px;display:block}
.f5-wavi{background:none;box-shadow:none;cursor:pointer;width:64px;height:64px;top:3px!important}
.f5-wavi svg{width:64px;height:64px}
.f5-lamp{width:4px;height:4px;border-radius:50%;background:#ededed;transition:opacity .3s}
.f5-stream{--working:#5ea1ff;--t1:#fff;--t3:#87888f;display:flex;flex-direction:column;gap:12px;width:350px}
.f5-sh{display:flex;align-items:center;gap:8px;font:500 14px/20px var(--ui);color:#fff;white-space:nowrap}
.f5-sh .f5-n{margin-left:auto;font:400 12px/16px var(--mono);color:#87888f}
.f5-sb{height:300px;display:flex;flex-direction:column;overflow:hidden;font:400 12px/18px var(--mono);color:#bcbdc6;white-space:pre}
.f5-sb>div{transition:opacity .4s}
.f5-sb .g{color:#3dd68c}.f5-sb .r{color:#ff5c5c}.f5-sb .d{color:#87888f}.f5-sb .w{color:#fff}.f5-sb .b{color:#5ea1ff}
.wv-term .f5-new{background:#5ea1ff1f;box-shadow:-16px 0 0 #5ea1ff1f,16px 0 0 #5ea1ff1f}
</style>`)
})()

/* ---------- PG1: quit, the sessions keep running, reopen ---------- */
const F5_ICON = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">\n  \n  <defs><linearGradient id=\"f5i-tile\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"1\"><stop offset=\"0\" stop-color=\"#14182a\"/><stop offset=\"1\" stop-color=\"#05060a\"/></linearGradient></defs>\n  <rect x=\"100\" y=\"100\" width=\"824\" height=\"824\" rx=\"186\" fill=\"url(#f5i-tile)\"/>\n  <rect x=\"101.5\" y=\"101.5\" width=\"821\" height=\"821\" rx=\"184.5\" fill=\"none\" stroke=\"#fff\" stroke-opacity=\"0.08\" stroke-width=\"3\"/>\n  <g transform=\"translate(232 302) scale(1.8181800000000001)\"><defs><linearGradient id=\"f5i-i-sky\" gradientUnits=\"userSpaceOnUse\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"231\"><stop offset=\"0\" stop-color=\"#ffffff\"/><stop offset=\"0.28\" stop-color=\"#cfdcf6\"/><stop offset=\"0.5\" stop-color=\"#f4f6ff\"/><stop offset=\"0.72\" stop-color=\"#d9c3dd\"/><stop offset=\"1\" stop-color=\"#f7ead8\"/></linearGradient><radialGradient id=\"f5i-i-c0\" gradientUnits=\"userSpaceOnUse\" cx=\"233\" cy=\"80\" r=\"280\"><stop offset=\"0\" stop-color=\"#6f93e6\" stop-opacity=\"0.55\"/><stop offset=\"1\" stop-color=\"#6f93e6\" stop-opacity=\"0\"/></radialGradient><radialGradient id=\"f5i-i-c1\" gradientUnits=\"userSpaceOnUse\" cx=\"583\" cy=\"127\" r=\"230\"><stop offset=\"0\" stop-color=\"#7f9ff0\" stop-opacity=\"0.45\"/><stop offset=\"1\" stop-color=\"#7f9ff0\" stop-opacity=\"0\"/></radialGradient><pattern id=\"f5i-i-scan\" width=\"4\" height=\"4\" patternUnits=\"userSpaceOnUse\"><rect width=\"4\" height=\"1.2\" fill=\"#1a1a2a\" fill-opacity=\"0.35\"/></pattern><filter id=\"f5i-i-glow\" x=\"-30%\" y=\"-60%\" width=\"160%\" height=\"220%\"><feGaussianBlur stdDeviation=\"12\"/></filter></defs><g data-letter=\"0\"><g data-layer=\"glow\" opacity=\"0.55\"><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"#8fb6ff\" filter=\"url(#f5i-i-glow)\"/></g><g data-layer=\"yellow\" transform=\"translate(4.5 8.1)\"><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"#f2c230\"/></g><g data-layer=\"red\" transform=\"translate(4.5 4.5)\"><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"#e2452c\"/></g><g data-layer=\"blue\" transform=\"translate(-4.5 -2.7)\"><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"#2f47e8\"/></g><g data-layer=\"silver\"><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"url(#f5i-i-sky)\"/><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"url(#f5i-i-c0)\"/><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"url(#f5i-i-c1)\"/><path d=\"M70.9 202.3 L138.6 106.9 L152.8 210.6 L144.3 228.7 L214.6 202.4 L307.9 2.4 L237.6 28.7 L193.0 124.4 L182.2 45.5 L191.6 32.3 L120.7 58.8 L74.2 124.4 L87.0 4.2 L26.6 26.9 L5.9 220.5 L0.0 228.8 Z\" fill=\"url(#f5i-i-scan)\"/></g></g></g>\n</svg>"
const F5_FEEDS = {
  claude: [
    '<span class="g">⏺</span> Read(src/auth/middleware.ts)', '  <span class="d">⎿  Read 61 lines</span>',
    '<span class="g">⏺</span> Update(src/auth/middleware.ts)', '  <span class="d">⎿  Updated with</span> <span class="g">12</span> <span class="d">additions and</span> <span class="r">4</span> <span class="d">removals</span>',
    '<span class="g">⏺</span> Bash(pnpm test auth)', '  <span class="d">⎿  14 passed</span>',
    '<span class="g">⏺</span> Update(docs/auth.md)', '  <span class="d">⎿  Updated with</span> <span class="g">30</span> <span class="d">additions</span>',
    '<span class="g">⏺</span> Bash(pnpm lint)', '  <span class="d">⎿  0 problems</span>',
    '<span class="g">⏺</span> Read(src/auth/refresh.ts)', '  <span class="d">⎿  Read 47 lines</span>',
    '<span class="g">⏺</span> Update(src/auth/refresh.ts)', '  <span class="d">⎿  Updated with</span> <span class="g">9</span> <span class="d">additions</span>',
    '<span class="g">⏺</span> Bash(pnpm test)', '  <span class="d">⎿  212 passed</span>'],
  codex: ['<span class="w">•</span> Explored src/auth', '  <span class="d">└ Read refresh.ts, session.ts</span>', '<span class="w">•</span> Edited src/auth/refresh.test.ts <span class="g">(+88</span> <span class="r">-0)</span>', '<span class="w">•</span> Ran pnpm vitest refresh', '  <span class="d">└</span> <span class="g">9 passed</span>', '<span class="w">•</span> Edited src/auth/rotate.test.ts <span class="g">(+41</span> <span class="r">-0)</span>', '<span class="w">•</span> Ran pnpm vitest auth', '  <span class="d">└</span> <span class="g">23 passed</span>', '<span class="w">•</span> Tests for token rotation are in.'],
  cursor: ['<span class="b">⬢</span> Read checkout/cart.ts', '<span class="b">⬢</span> Read checkout/price.ts', '<span class="b">⬢</span> Grep "formatPrice"  <span class="d">12 matches</span>', '<span class="b">⬢</span> Edit checkout/price.ts  <span class="g">+18</span> <span class="r">-6</span>', '<span class="b">⬢</span> $ pnpm bench checkout', '  <span class="d">p95 412ms → 188ms</span>', '<span class="b">⬢</span> Edit checkout/cart.ts  <span class="g">+7</span> <span class="r">-2</span>', '<span class="b">⬢</span> $ pnpm bench checkout --full', '  <span class="p">Run pnpm bench checkout --full?</span>']
}

const F5_PRIOR = {
  codex: ['<span class="w">•</span> Explored src/auth', '  <span class="d">└ Listed 14 files</span>', '<span class="w">•</span> Ran pnpm vitest auth --run', '  <span class="d">└</span> <span class="g">14 passed</span>', '<span class="w">•</span> Read src/auth/refresh.ts', '<span class="w">•</span> Planning tests for token rotation'],
  cursor: ['<span class="b">⬢</span> Read checkout/index.ts', '<span class="b">⬢</span> $ pnpm bench checkout', '  <span class="d">p95 412ms</span>', '<span class="b">⬢</span> Grep "useMemo" checkout/', '  <span class="d">4 matches</span>', '<span class="b">⬢</span> Read checkout/summary.tsx']
}

EXP.PG1 = {
  big: true,
  dur: 15,
  label: 'PG1 Quit, they keep going',
  note: '',
  async play(_cv, run) {
    // Dock
    const DW = 420, DX = (1280 - DW) / 2
    const dock = run.add(`<div class="f5-dock" style="left:${DX}px;top:676px;width:${DW}px;height:76px"></div>`)
    ;[0, 1, 2, 4, 5].forEach(i => run.add(`<div class="f5-app" style="left:${14 + i * 66}px;top:11px"></div>`, dock))
    const app = run.add(`<div class="f5-wavi" style="left:${14 + 3 * 66 - 5}px">${F5_ICON}</div>`, dock)
    const lamp = run.add(`<div class="f5-lamp" style="left:${14 + 3 * 66 + 25}px;top:68px"></div>`, dock)

    // the window
    const box = run.add(`<div style="left:0;top:0;width:1280px;height:648px;transform-origin:0 0"></div>`)
    const w = wv.window(box, { x: 0, y: 0, w: 1280, h: 648 })
    const SES = [
      { title: 'Cookie session migration', branch: 'jacob/session-cookie', status: 'running', agent: 'claude', time: '4m', selected: true },
      { title: 'Refresh token tests', branch: 'jacob/refresh-tests', status: 'running', agent: 'codex', time: '6m' },
      { title: 'Checkout performance', branch: 'jacob/checkout-perf', status: 'running', agent: 'cursor', time: '11m' }]
    wv.sidebar(w.side, { projects: [{ name: 'acme-web', colour: 1, sessions: SES }, { name: 'terminal-reborn', colour: 2, sessions: [{ title: 'Git graph layout', branch: 'jacob/graph-layout', status: 'done_unread', agent: 'kimi', time: '21m' }] }] })
    wv.header(w.main, { title: 'Cookie session migration', branch: 'jacob/session-cookie', git: 'Commit' })
    const pre = ['<span class="d">›</span> move the session store to signed cookies and add a migration', '',
      '<span class="g">⏺</span> Read(src/auth/session.ts)', '  <span class="d">⎿  Read 84 lines</span>',
      '<span class="g">⏺</span> Update(src/auth/session.ts)', '  <span class="d">⎿  Updated with</span> <span class="g">42</span> <span class="d">additions and</span> <span class="r">17</span> <span class="d">removals</span>',
      '<span class="g">⏺</span> Bash(pnpm prisma migrate dev)', '  <span class="d">⎿  Migration 0042_signed_cookie applied</span>']
    // Claude Code's TUI: output, then the working line and the prompt right under it (they reach the bottom once it fills)
    const term = wv.terminal(w.main, { lines: [] })
    term.style.whiteSpace = 'normal'
    const out = run.add(`<div style="position:static;white-space:pre">${pre.map((l) => `<div>${l || '&nbsp;'}</div>`).join('')}</div>`, term)
    const tui = run.add(`<div style="position:static;white-space:pre;margin-top:20px"><span class="y">✻</span> <span class="s">Working…</span> <span class="d">(<span class="f5-sec">96</span>s · esc to interrupt)</span>\n\n<span class="d">${'─'.repeat(128)}</span>\n<span class="w">›</span> <span class="cur"></span>\n<span class="d">${'─'.repeat(128)}</span></div>`, term)
    const sec = tui.querySelector('.f5-sec')
    run.every(1000, () => { sec.textContent = String(+sec.textContent + 1) })
    const feedA = F5_FEEDS.claude
    let nA = 0
    const pushA = (fresh) => { if (nA >= feedA.length) return; const d = document.createElement('div'); d.innerHTML = feedA[nA++] || '&nbsp;'; if (fresh) d.className = 'f5-new'; out.appendChild(d); while (term.scrollHeight > term.clientHeight + 2 && out.firstChild) out.removeChild(out.firstChild) }
    // what each session has written while the window is closed (shown as streams outside it)
    let open = true, missed = []
    run.every(700, () => { if (open) pushA(false) })
    await run.wait(2200)

    await run.press(['⌘', 'Q'], 600, 300, 'q')
    open = false
    const ic0 = run.at(app)
    await run.anim(box, [{ transform: 'none', opacity: 1 }, { transform: `translate(${ic0.x - 19}px,${ic0.y - 10}px) scale(.03)`, opacity: .3 }], { duration: 700, easing: 'cubic-bezier(.7,0,.3,1)' })
    box.style.visibility = 'hidden'
    run.fx(lamp, [{ opacity: 1 }, { opacity: 0 }], { duration: 300 })

    // the sessions, still running with no window
    const streams = SES.map((s, i) => {
      const el = run.add(`<div class="f5-stream" style="left:${70 + i * 395}px;top:150px"><div class="f5-sh">${wv.glyph('running')}<span style="display:flex">${wv.mark(s.agent, 16)}</span>${wv.esc(s.title)}<span class="f5-n">${['4:12', '6:40', '11:05'][i]}</span></div><div class="f5-sb"></div></div>`)
      run.fx(el, [{ opacity: 0, transform: 'translateY(10px)' }, { opacity: 1, transform: 'none' }], { duration: 500, delay: 200 + i * 120 })
      const st = { el, body: el.querySelector('.f5-sb'), clock: el.querySelector('.f5-n'), feed: i === 0 ? feedA : F5_FEEDS[s.agent], n: i === 0 ? nA : 0, t: [252, 400, 665][i] }
      const prior = i === 0 ? [...pre.slice(2), ...feedA.slice(0, nA)] : F5_PRIOR[s.agent]
      prior.slice(-12).forEach((l) => { const d = document.createElement('div'); d.innerHTML = l; st.body.appendChild(d) })
      return st
    })
    const tickStream = (s) => {
      if (s.n >= s.feed.length) return
      const d = document.createElement('div'); d.innerHTML = s.feed[s.n++]; s.body.appendChild(d)
      if (s === streams[0]) { missed.push(nA); nA++ }
      while (s.body.children.length > 15) s.body.removeChild(s.body.firstChild)
    }
    run.every(520, () => { if (!open) streams.forEach((s, i) => { if (Math.random() < [.9, .7, .6][i]) tickStream(s) }) })
    run.every(1000, () => { if (!open) streams.forEach((s) => { s.t++; s.clock.textContent = `${Math.floor(s.t / 60)}:${String(s.t % 60).padStart(2, '0')}` }) })
    // a click on the Dock icon while quit reopens at once (registered now, so an early click is not lost)
    let tapped = false, wake = null
    run.on(app, 'click', () => { if (!open && !tapped) { tapped = true; wake?.() } })
    await Promise.race([run.wait(4200), new Promise((r) => { wake = r })])
    if (!tapped) await run.act(app, { ms: 900 })
    open = false
    // back: each stream folds into its session; the window opens where everything got to
    streams.forEach((s, i) => run.fx(s.el, [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: `translate(${ic0.x - 70 - i * 395 - 175}px,${ic0.y - 300}px) scale(.2)` }], { duration: 520, easing: 'cubic-bezier(.7,0,.3,1)' }))
    await run.wait(380)
    const rows = [...w.side.querySelectorAll('.wv-row')]
    const setRow = (r, st) => { r.dataset.s = wv.status(st); r.querySelector('.wv-gl').innerHTML = wv.glyph(st); r.toggleAttribute('data-att', st === 'needs_you') }
    setRow(rows[1], 'done_unread'); setRow(rows[2], 'needs_you')
    // the lines the selected session wrote while closed, marked
    nA -= missed.length
    for (let i = 0; i < missed.length; i++) pushA(true)
    open = true
    box.style.visibility = 'visible'
    run.fx(lamp, [{ opacity: 0 }, { opacity: 1 }], { duration: 300 })
    await run.anim(box, [{ transform: `translate(${ic0.x - 19}px,${ic0.y - 10}px) scale(.03)`, opacity: .3 }, { transform: 'none', opacity: 1 }], { duration: 640, easing: 'cubic-bezier(.3,1.2,.4,1)' })
    streams.forEach(s => s.el.remove())
    term.querySelectorAll('.f5-new').forEach(l => run.fx(l, [{ background: '#5ea1ff1f', boxShadow: '-16px 0 0 #5ea1ff1f,16px 0 0 #5ea1ff1f' }, { background: '#5ea1ff00', boxShadow: '-16px 0 0 #5ea1ff00,16px 0 0 #5ea1ff00' }], { duration: 2400, delay: 900 }))
    ;[rows[1], rows[2]].forEach(r => run.fx(r, [{ background: '#ffffff14' }, { background: '#ffffff00' }], { duration: 1600, delay: 300 }))
    await run.wait(3600)
  }
}
