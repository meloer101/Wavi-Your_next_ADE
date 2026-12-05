import { SPRING, EXP } from './core.js'
import { wv } from './shell.js'
import { markUrl } from './marks.js'

/* Formal drawings, part 1: the hero (PA1, from A1) and dispatch (PB1, from B1). Every window is drawn with the
   faithful primitives in shell.js (wv.*); only the travelling pieces (the split sentence, the task and report chips)
   are site motion on top. Copy follows the app's `en` messages (gui/Dispatch.tsx, sidebar, composer). */
(() => {
if (!document.getElementById('f-1')) {
  const s = document.createElement('style'); s.id = 'f-1'
  s.textContent = `
.f1-ov{background:none!important;box-shadow:none!important;border-radius:0!important;overflow:visible!important;pointer-events:none}
.f1-ov>*{pointer-events:auto}
.f1-mark{position:absolute;display:flex;flex-direction:column;align-items:center;gap:6px;width:200px;margin-left:-100px}
.f1-mark img{width:92px;height:92px;object-fit:contain;filter:drop-shadow(0 12px 22px #000d)}
.f1-mark b{font:500 14px/20px var(--ui);color:var(--t1);white-space:nowrap}
.f1-mark span{display:inline-flex;align-items:center;gap:6px;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.f1-chip{position:absolute;left:0;top:0;display:inline-flex;align-items:center;gap:6px;height:24px;padding:0 9px;border-radius:12px;background:#1e1e24;box-shadow:inset 0 0 0 1px #ffffff26,0 6px 18px #000a,0 0 16px #5ea1ff55;font:500 12px/16px var(--ui);color:var(--t1);white-space:nowrap;z-index:4;pointer-events:none}
.f1-chip[data-tone=done]{box-shadow:inset 0 0 0 1px #3dd68c66,0 6px 18px #000a,0 0 16px #3dd68c55}
.f1-acts{display:flex;justify-content:flex-end;gap:8px;margin-top:-4px}
.f1-acts .wv-btn{height:28px;padding:0 12px;font-weight:500;cursor:pointer}
.f1-acts .f1-go{background:#fff;color:#0d0d10}
.f1-pend{width:14px;height:14px;border-radius:50%;border:1.5px dashed var(--t3)}
.f1-act{color:var(--t3)}
.wv-par.f1-ping{animation:f1-ping .7s ease-out}
@keyframes f1-ping{from{box-shadow:0 0 0 0 #ffffffaa}to{box-shadow:0 0 0 16px #ffffff00}}
`
  document.head.appendChild(s)
}

/** PA1's window opacity while the composer and the split play over it */
const DIM = 0.45
const fade = (run, el, d = 0, y = 10) => run.fx(el, [{ opacity: 0, transform: `translateY(${y}px)` }, { opacity: 1, transform: 'none' }], { duration: 460, delay: d })
async function typeIn(run, el, text, cps = 40) { for (let i = 1; i <= text.length; i++) { el.textContent = text.slice(0, i); await run.wait(1000 / cps) } }
/** a transparent layer that carries the shell's variables and fonts, for pieces that fly over the canvas */
const layer = (run, { x = 0, y = 0, w = 1280, h = 768 } = {}) => run.add(`<div class="wv-win f1-ov" style="left:${x}px;top:${y}px;width:${w}px;height:${h}px;z-index:20"></div>`)

/** narrow the 720 chat column and composer to a card's width */
function fit(card, w) {
  const col = card.querySelector('.wv-col'); if (col) { col.style.width = `${w}px`; col.style.marginLeft = `${-w / 2}px`; col.style.transition = 'transform .5s cubic-bezier(.2,.7,.2,1)' }
  const cmp = card.querySelector('.wv-cmp'); if (cmp) { cmp.style.width = `${w}px`; cmp.style.marginLeft = `${-w / 2}px` }
}
/** keep the newest item above the composer, as the app scrolls to the bottom */
function follow(card) {
  const col = card.querySelector('.wv-col'), feed = card.querySelector('.wv-feed'), cmp = card.querySelector('.wv-cmp')
  const room = feed.clientHeight - (cmp ? cmp.offsetHeight + 24 : 0)
  const over = col.scrollHeight - room
  col.style.transform = over > 0 ? `translateY(${-over}px)` : ''
}

/* a dispatched child's label, as gui/Dispatch.tsx NodeLabel draws it */
function kidLabel(k, { state, time = '', changes = '', action = '', task = '', reported = false }) {
  const lab = k.lab, t = lab.querySelector('.wv-kti'), w = lab.querySelector('.wv-k3')
  if (state === 'pending') { t.style.display = 'none'; w.dataset.tone = ''; w.innerHTML = `<span class="f1-act">${wv.esc(task)}</span>`; return }
  k.set(state)
  t.style.display = ''
  t.innerHTML = `${changes ? `<span style="color:var(--add)">${changes.split(' ')[0]}</span> <span style="color:var(--del)">${changes.split(' ')[1] || ''}</span>  ` : ''}${wv.esc(time)}`
  const word = { running: 'Running', done: 'Done', needs_you: 'Needs you', error: 'Error' }[state]
  w.innerHTML = `<span>${word}</span>${action ? ` <span class="f1-act">· ${wv.esc(action)}</span>` : ''}${reported ? ' <span class="f1-act">· Report sent back</span>' : ''}`
}
/** the dispatch block's head while it waits for Start (Dispatch.tsx: wants · Based on) and after */
function head(d, { pending, n, base = 'main' }) {
  const hd = d.el.querySelector('.wv-dh')
  hd.firstElementChild.outerHTML = pending ? wv.glyph('needs_you') : wv.icon('Split', 16)
  hd.querySelector('b').textContent = pending ? `Wants to open ${n} sessions` : `Dispatched ${n} sessions`
  hd.querySelector('.f1-base')?.remove()
  if (pending) hd.querySelector('b').insertAdjacentHTML('afterend', `<span class="f1-base f1-act">Based on ${base}</span>`)
  d.el.querySelector('.wv-counts').style.visibility = pending ? 'hidden' : ''
  d.timer.style.visibility = pending ? 'hidden' : ''
}
/** sidebar row bits */
const setRow = (r, st) => { r.dataset.s = wv.status(st); r.querySelector('.wv-gl').innerHTML = wv.glyph(st); if (st === 'needs_you' || st === 'need') r.setAttribute('data-att', ''); else r.removeAttribute('data-att') }
function fold(r, counts, open = true) {
  const f = r.querySelector('.wv-fold'); if (!f) return
  f.querySelector('.wv-chev').outerHTML = wv.icon(open ? 'ChevronDown' : 'ChevronRight', 16, 'wv-chev')
  f.querySelectorAll('.wv-cnt').forEach((c) => c.remove())
  f.insertAdjacentHTML('beforeend', counts.filter(([, n]) => n).map(([g, n]) => `<span class="wv-cnt">${g === 'done' ? `<span style="color:var(--done);display:inline-flex">${wv.icon('Check', 14)}</span>` : wv.glyph(g)}${n}</span>`).join(''))
}
const ring = (strip, i, st) => { const r = strip?.querySelectorAll('.wv-ring')[i]; if (r) r.dataset.s = st }
const stripCount = (strip, n) => { const c = strip?.querySelector('.wv-cnt'); if (c) c.innerHTML = n ? `${wv.glyph('running')}${n}` : `<span style="color:var(--done);display:inline-flex">${wv.icon('Check', 14)}</span>` }
/** a chip that travels a dispatch wire (graph coordinates); back = report coming home */
async function carry(run, d, i, html, { back = false, dur = 900, tone = '' } = {}) {
  const graph = d.el.querySelector('.wv-graph'), path = d.kids[i].wire.querySelector('.wv-wire')
  const chip = wv.put(graph, `<span class="f1-chip"${tone ? ` data-tone="${tone}"` : ''}>${html}</span>`)
  await run.travel(chip, path, dur, back)
  run.fx(chip, [{ opacity: 1 }, { opacity: 0 }], { duration: 220 })
  run.wait(240).then(() => chip.remove()).catch(() => {})
}
const ping = (d) => { const p = d.el.querySelector('.wv-par'); p.classList.remove('f1-ping'); void p.offsetWidth; p.classList.add('f1-ping') }
const clock = (s) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`

/* ---------------------------------------------------------------- PA1 · hero */
/* terminal colours inline: the site's own `.g` class (a status dot) would restyle a `.g` span */
const T = { g: '#3dd68c', r: '#ff5c5c', c: '#4ccce6', d: '#87888f', w: '#ffffff' }
const col_ = (k, t) => `<span style="color:${T[k]}${k === 'w' ? ';font-weight:500' : ''}">${t}</span>`
/** Codex's welcome box, padded on the visible text so the right edge lines up */
function box(rows, w = 45) {
  const vis = (s) => s.replace(/<[^>]+>/g, '').replace(/&gt;/g, '>').replace(/&lt;/g, '<').replace(/&amp;/g, '&')
  return [col_('d', `╭${'─'.repeat(w - 2)}╮`), ...rows.map((r) => `${col_('d', '│')} ${r}${' '.repeat(Math.max(0, w - 4 - vis(r).length))} ${col_('d', '│')}`), col_('d', `╰${'─'.repeat(w - 2)}╯`)]
}
const CODEX = [
  ...box([col_('w', '&gt;_ OpenAI Codex'), '', `${col_('d', 'model:')}     gpt-5-codex   ${col_('c', '/model')}`, `${col_('d', 'directory:')} ~/code/acme-web`]),
  '',
  `${col_('d', '›')} Add tests for the refresh-token flow in`,
  '  src/auth/refresh.ts',
  ''
]
const CODEX_LOOP = [
  `${col_('w', '•')} Explored`,
  `  ${col_('d', '└')} Read refresh.ts, session.ts`,
  `${col_('w', '•')} Ran ${col_('c', 'pnpm vitest run auth')}`,
  `  ${col_('d', '└')} ${col_('g', '9 passed')} ${col_('d', '(1.42s)')}`,
  `${col_('w', '•')} Edited src/auth/refresh.test.ts (${col_('g', '+88')} ${col_('r', '-0')})`,
  `${col_('w', '•')} Ran ${col_('c', 'pnpm vitest run refresh')}`,
  `  ${col_('d', '└')} ${col_('g', '14 passed')} ${col_('d', '(1.61s)')}`,
  `${col_('w', '•')} Edited src/auth/rotate.test.ts (${col_('g', '+41')} ${col_('r', '-3')})`,
  '',
  `${col_('d', '◦')} Working ${col_('d', '(18s • esc to interrupt)')}`,
  ''
]

EXP.PA1 = {
  big: true,
  dur: 23,
  label: 'PA1 一句话分出三条线',
  note: '',
  async play(cv, run) {
    const ov = layer(run)
    // the window is there from the first frame, dimmed behind the composer (the hero must not open on an empty stage):
    // the day already in the sidebar, the dispatcher's card on the left, an empty card on the right
    const W = wv.window(cv, { right: 432 }); cv.insertBefore(W.el, cv.firstChild)
    run.fx(W.el, [{ opacity: 0, transform: 'scale(1.035)' }, { opacity: DIM, transform: 'none' }], { duration: 700 })
    const sb = wv.sidebar(W.side, {
      projects: [
        { name: 'acme-web', colour: 1, sessions: [
          { id: 'lead', title: 'Auth refactor', branch: 'main', agent: 'claude', status: 'running', selected: true },
          { title: 'Checkout performance', branch: 'you/checkout-perf', agent: 'cursor', status: 'needs_you', time: '12m' },
          { title: 'Git graph layout', branch: 'you/graph-layout', agent: 'kimi', status: 'error', time: '3m' }
        ] },
        { name: 'wavi-site', colour: 2, sessions: [{ title: 'Fix mobile nav jitter', branch: 'you/mobile-nav', agent: 'copilot', status: 'done', time: '2m' }] }
      ]
    })
    const lead = sb.rows.get('lead')
    ;[...W.side.querySelectorAll('.wv-row')].forEach((r, n) => fade(run, r, 200 + n * 70, 0))
    // the composer over it, high enough to be in the first screen
    const cwrap = run.add(`<div class="wv-win f1-ov" style="left:280px;top:170px;width:720px;height:110px;z-index:21"></div>`)
    const c0 = wv.composer(cwrap, { placeholder: 'Ask Claude Code…' })
    c0.input.removeAttribute('data-ph')
    await run.anim(cwrap, [{ opacity: 0, transform: 'translateY(18px) scale(.97)' }, { opacity: 1, transform: 'none' }], { duration: 600 })
    const SENT = 'Split the auth refactor: tests to Codex, cleanup to Gemini, docs to Claude'
    await typeIn(run, c0.input, SENT, 46)
    await run.act(c0.send, { ms: 900 })
    // the sentence leaves the composer
    const bw = wv.put(ov, `<div style="position:absolute;left:0;top:118px;width:1280px;display:flex;justify-content:center"><div class="wv-bub">${SENT}</div></div>`)
    run.fx(cwrap, [{ opacity: 1 }, { opacity: 0, transform: 'translateY(20px)' }], { duration: 380 })
    await run.anim(bw, [{ opacity: 0, transform: 'translateY(60px)' }, { opacity: 1, transform: 'none' }], { duration: 620 })
    cwrap.remove()
    // it splits three ways, each piece becomes a session
    const svg = run.svg()
    const ENDS = [
      { x: 330, y: 430, word: 'tests', agent: 'codex', title: 'Auth tests' },
      { x: 640, y: 470, word: 'cleanup', agent: 'gemini', title: 'Remove localStorage reads' },
      { x: 950, y: 430, word: 'docs', agent: 'claude', title: 'Session docs' }
    ]
    const paths = ENDS.map((e) => run.path(svg, `M640 160 C 640 300, ${e.x} 280, ${e.x} ${e.y - 52}`, 'stroke="#ffffff40" stroke-width="1.4" stroke-dasharray="3 5"'))
    await Promise.all(paths.map((p, i) => run.wait(i * 90).then(() => run.draw(p, 520))))
    paths.forEach((p) => { p.style.strokeDasharray = '3 5' })
    const marks = []
    await Promise.all(ENDS.map(async (e, i) => {
      await run.wait(i * 140)
      const pk = run.add(`<div class="packet">${e.word}</div>`)
      await run.travel(pk, paths[i], 820)
      run.fx(pk, [{ opacity: 1 }, { opacity: 0 }], { duration: 240 })
      const m = wv.put(ov, `<div class="f1-mark" style="left:${e.x}px;top:${e.y - 46}px"><img src="${markUrl(e.agent)}" alt=""><b>${e.title}</b><span>${wv.glyph('running')}Running</span></div>`)
      await run.anim(m, [{ opacity: 0, transform: 'scale(.5)', filter: 'blur(8px)' }, { opacity: 1, transform: 'none', filter: 'blur(0)' }], { duration: 640, easing: SPRING })
      marks.push({ m, e, i })
    }))
    await run.wait(700)

    // the window comes up to full strength around them: the dispatcher on the left, Codex on the right
    run.fx(W.el, [{ opacity: DIM }, { opacity: 1 }], { duration: 600 })
    run.fx(svg, [{ opacity: 1 }, { opacity: 0 }], { duration: 400 })
    const KIDS = [
      { title: 'Auth tests', branch: 'you/auth-tests', agent: 'codex', task: 'Add tests for the refresh-token flow' },
      { title: 'Remove localStorage reads', branch: 'you/cleanup', agent: 'gemini', task: 'Drop the localStorage reads' },
      { title: 'Session docs', branch: 'you/session-docs', agent: 'claude', task: 'Document the signed session cookie' }
    ]
    // the would-be sessions wait under the dispatcher until Start (sidebar/SubagentRow: Waiting to start)
    const pend = KIDS.map((k) => wv.node(`<div class="wv-row" data-depth="1"><div class="wv-l"><span class="wv-gl"><span class="f1-pend"></span></span><span class="wv-tt" style="color:var(--t2)">${wv.esc(k.title)}</span><span class="wv-time">Waiting to start</span></div></div>`))
    pend.forEach((r) => { r.style.opacity = 0 }); lead.after(...pend)
    // the marks fly home into those rows
    await Promise.all(marks.map(async ({ m, i }) => {
      await run.wait(i * 130)
      const img = m.querySelector('img'); m.querySelectorAll('b,span').forEach((l) => run.fx(l, [{ opacity: 1 }, { opacity: 0 }], { duration: 200 }))
      const from = run.at(img), to = run.at(pend[i].querySelector('.wv-gl'))
      await run.anim(m, [{ transform: 'none', opacity: 1 }, { transform: `translate(${to.x - from.x}px,${to.y - from.y}px) scale(${16 / 92})`, opacity: .6 }], { duration: 760, easing: 'cubic-bezier(.6,0,.2,1)' })
      m.remove()
      run.fx(pend[i], [{ opacity: 0, transform: 'translateX(-8px)' }, { opacity: 1, transform: 'none' }], { duration: 360 })
    }))

    // left card: the dispatcher's chat
    wv.header(W.main, { title: 'Auth refactor', branch: 'main', git: 'Commit' })
    const { col } = wv.feed(W.main)
    let cmp = wv.composer(W.main, {})
    fit(W.main, 524)
    cmp.el.style.opacity = 0
    const ub = wv.user(col, SENT, { turn: false }); ub.style.opacity = 0
    // the sentence settles as the chat's first bubble
    const a = run.at(bw.firstElementChild), b = run.at(ub.firstElementChild)
    await run.anim(bw.firstElementChild, [{ transform: 'none' }, { transform: `translate(${b.l + b.w - (a.l + a.w)}px,${b.t - a.t}px)`, maxWidth: `${b.w}px` }], { duration: 600 })
    bw.remove(); ub.style.opacity = 1
    const say = wv.text(col, 'Three independent pieces. Each gets its own branch and worktree.'); fade(run, say, 80)
    run.fx(cmp.el, [{ opacity: 0, transform: 'translateY(12px)' }, { opacity: 1, transform: 'none' }], { duration: 460, delay: 200 })
    // the first dispatch always asks (PRD: Wants to open N sessions → Start N)
    const d = wv.dispatch(col, { lead: 'claude', kids: KIDS.map((k) => ({ title: k.title, agent: k.agent, state: 'pending' })), timer: '0:00' })
    head(d, { pending: true, n: 3 })
    d.kids.forEach((k, i) => kidLabel(k, { state: 'pending', task: KIDS[i].task }))
    const acts = wv.put(col, `<div class="f1-acts"><span class="wv-btn" data-fill>Deny</span><span class="wv-btn f1-go">Start 3</span></div>`)
    fade(run, d.el, 200); fade(run, acts, 320)
    setRow(lead, 'needs_you'); lead.querySelector('.wv-l').insertAdjacentHTML('beforeend', '<span class="wv-time">waiting &lt;1m</span>')
    await run.act(acts.querySelector('.f1-go'), { ms: 1200 })
    run.fx(acts, [{ opacity: 1 }, { opacity: 0 }], { duration: 220 }); run.wait(240).then(() => acts.remove()).catch(() => {})
    head(d, { pending: false, n: 3 }); ping(d)
    setRow(lead, 'running'); lead.querySelector('.wv-time')?.remove()
    const ACT = [['Reading src/auth/refresh.ts', 'Editing refresh.test.ts', 'Running pnpm vitest'], ['Searching localStorage', 'Editing src/store.ts', 'Running pnpm lint'], ['Reading README.md', 'Editing SECURITY.md']]
    d.kids.forEach((k, i) => kidLabel(k, { state: 'running', time: '0:00', action: ACT[i][0] }))
    // sidebar: the waiting rows become sessions under a members line
    pend.forEach((r) => r.remove())
    lead.insertAdjacentHTML('beforeend', `<div class="wv-l wv-fold">${wv.icon('ChevronDown', 16, 'wv-chev')}<span>3 members</span></div>`)
    fold(lead, [['running', 3]])
    const kidRows = KIDS.map((k) => wv.node(wv.row({ title: k.title, branch: k.branch, agent: k.agent, status: 'running', depth: 1 })))
    lead.after(...kidRows)
    kidRows.forEach((r, i) => fade(run, r, i * 70, 0))
    const grp = lead.parentNode, fl = lead.querySelector('.wv-fold')
    const top = lead.offsetTop + fl.offsetTop + 20, last = kidRows[kidRows.length - 1]
    grp.insertAdjacentHTML('beforeend', `<i class="wv-tree" style="top:${top}px;height:${last.offsetTop + 16 - top - 8}px"></i>`)
    kidRows.forEach((k) => grp.insertAdjacentHTML('beforeend', `<i class="wv-bend" style="top:${k.offsetTop + 8}px;height:9px"></i>`))
    const tail = wv.text(col, 'They report back here when they finish.'); fade(run, tail, 160)
    const old = cmp.el
    cmp = wv.composer(W.main, { strip: { kids: KIDS.map((k) => ({ agent: k.agent, state: 'running' })) } })
    old.remove(); fit(W.main, 524); fade(run, cmp.strip, 0, 8)
    follow(W.main)

    // right card: Codex picks up the tests
    kidRows[0].classList.add('sel')
    const rh = wv.header(W.right, { title: 'Auth tests', branch: 'you/auth-tests', git: null, tools: false })
    rh.el.insertAdjacentHTML('beforeend', `<span class="wv-ib">${wv.icon('Ellipsis')}</span><span class="wv-ib">${wv.icon('X')}</span>`)
    const term = wv.terminal(W.right, { lines: [] })
    run.fx(W.right.firstElementChild, [{ opacity: 0 }, { opacity: 1 }], { duration: 400, delay: 300 })
    let ln = 0, lp = 0
    const push = (html) => { term.insertAdjacentHTML('beforeend', (term.innerHTML ? '\n' : '') + html); while (term.scrollHeight > term.clientHeight + 2) term.innerHTML = term.innerHTML.slice(term.innerHTML.indexOf('\n') + 1) }
    run.every(140, () => { if (ln < CODEX.length) push(CODEX[ln++]) })
    await run.wait(1600)
    run.every(720, () => push(CODEX_LOOP[lp++ % CODEX_LOOP.length]))

    // time runs; the children work, two of them finish and report home
    let s = 0, running = 3
    const state = KIDS.map(() => 'running')
    run.every(1000, () => { s++; d.timer.textContent = clock(s); d.kids.forEach((k, i) => { if (state[i] === 'running') kidLabel(k, { state: 'running', time: clock(s), action: ACT[i][Math.min(ACT[i].length - 1, Math.floor(s / 2))] }) }) })
    const finish = async (i, rep) => {
      state[i] = 'done'; running--
      kidLabel(d.kids[i], { state: 'done', time: clock(s), changes: rep.changes, reported: true })
      setRow(kidRows[i], 'done')
      fold(lead, [['running', running], ['done', 3 - running]])
      ring(cmp.strip, i, 'done'); stripCount(cmp.strip, running)
      d.el.querySelector('.wv-counts').innerHTML = `<span class="wv-cnt">${wv.glyph('running')}${running}</span>`
      await carry(run, d, i, `<span style="color:var(--done);display:inline-flex">${wv.icon('Check', 12)}</span>Report`, { back: true, tone: 'done', dur: 800 })
      ping(d)
      const r = wv.report(col, { agent: rep.agent, title: rep.title, branch: rep.branch, changes: rep.changes, summary: rep.summary, time: rep.time })
      fade(run, r, 0, 12); follow(W.main)
    }
    await run.wait(2600)
    await finish(2, { agent: 'claude', title: 'Session docs', branch: 'you/session-docs', changes: '+38 −6', summary: 'README and SECURITY.md describe the signed session cookie.', time: '12:24' })
    await run.wait(2400)
    await finish(1, { agent: 'gemini', title: 'Remove localStorage reads', branch: 'you/cleanup', changes: '+12 −31', summary: 'Removed 6 localStorage reads in 3 files; lint is clean.', time: '12:25' })
    await run.wait(5200)
  }
}

/* ---------------------------------------------------------------- PB1 · dispatch, there and back */
EXP.PB1 = {
  big: true,
  dur: 21,
  label: 'PB1 拆开送出，沿线回报',
  note: '',
  async play(cv, run) {
    const W = wv.window(cv)
    run.fx(W.el, [{ opacity: 0 }, { opacity: 1 }], { duration: 400 })
    const sb = wv.sidebar(W.side, {
      projects: [
        { name: 'acme-web', colour: 1, sessions: [
          { id: 'lead', title: 'Login page cleanup', branch: 'main', agent: 'claude', status: 'idle', selected: true },
          { title: 'Checkout performance', branch: 'you/checkout-perf', agent: 'cursor', status: 'idle', time: '1h' },
          { title: 'Fix mobile nav jitter', branch: 'you/mobile-nav', agent: 'copilot', status: 'done', time: '2m' }
        ] },
        { name: 'docs', colour: 2, sessions: [{ title: 'Pricing page copy', branch: 'main', agent: 'opencode', status: 'idle', time: '3h' }] }
      ]
    })
    const lead = sb.rows.get('lead')
    wv.header(W.main, { title: 'Login page cleanup', branch: 'main', git: 'Commit' })
    const { col } = wv.feed(W.main)
    let cmp = wv.composer(W.main, {})
    const TASK = 'Write the login tests with Cursor, and have Gemini drop the localStorage reads'
    await run.wait(500)
    await typeIn(run, cmp.input, TASK, 48)
    await run.act(cmp.send, { ms: 800 })
    cmp.input.textContent = ''
    const ub = wv.user(col, TASK, { turn: false })
    await run.anim(ub, [{ opacity: 0, transform: 'translateY(420px)' }, { opacity: 1, transform: 'none' }], { duration: 560 })
    setRow(lead, 'running'); lead.querySelector('.wv-l').insertAdjacentHTML('beforeend', '<span class="wv-time">now</span>')
    await run.wait(500)
    const say = wv.text(col, 'Two independent pieces, so two sessions: one for the tests, one for the cleanup.'); fade(run, say)
    await run.wait(600)

    // it asks first: Wants to open 2 sessions · Based on main · Deny / Start 2
    const KIDS = [
      { title: 'Login tests', agent: 'cursor', branch: 'you/login-tests', task: 'Write the login tests' },
      { title: 'Remove localStorage reads', agent: 'gemini', branch: 'you/cleanup', task: 'Drop the localStorage reads' }
    ]
    const d = wv.dispatch(col, { lead: 'claude', kids: KIDS.map((k) => ({ title: k.title, agent: k.agent, state: 'pending' })), timer: '0:00' })
    head(d, { pending: true, n: 2 })
    d.kids.forEach((k, i) => kidLabel(k, { state: 'pending', task: KIDS[i].task }))
    const acts = wv.put(col, `<div class="f1-acts"><span class="wv-btn" data-fill>Deny</span><span class="wv-btn f1-go">Start 2</span></div>`)
    fade(run, d.el); fade(run, acts, 160)
    setRow(lead, 'needs_you'); lead.querySelector('.wv-time').textContent = 'waiting <1m'
    // the two would-be sessions wait under it in the sidebar
    const pend = KIDS.map((k) => {
      const r = wv.node(`<div class="wv-row" data-depth="1"><div class="wv-l"><span class="wv-gl"><span class="f1-pend"></span></span><span class="wv-tt" style="color:var(--t2)">${wv.esc(k.title)}</span><span class="wv-time">Waiting to start</span></div></div>`)
      fade(run, r, 120, 0); return r
    })
    lead.after(...pend)
    await run.act(acts.querySelector('.f1-go'), { ms: 1600 })

    // Start: the task leaves along each wire; the children open as sessions
    run.fx(acts, [{ opacity: 1 }, { opacity: 0 }], { duration: 240 }); run.wait(260).then(() => acts.remove()).catch(() => {})
    head(d, { pending: false, n: 2 })
    ping(d)
    setRow(lead, 'running'); lead.querySelector('.wv-time').textContent = 'now'
    await Promise.all(KIDS.map(async (k, i) => {
      await run.wait(i * 180)
      d.kids[i].set('pending')
      await carry(run, d, i, `${wv.mark(k.agent, 12)}${wv.esc(k.task)}`, { dur: 900 })
      kidLabel(d.kids[i], { state: 'running', time: '0:00', action: 'Starting' })
    }))
    // sidebar: the waiting rows become sessions under a members line
    pend.forEach((r) => r.remove())
    lead.insertAdjacentHTML('beforeend', `<div class="wv-l wv-fold">${wv.icon('ChevronDown', 16, 'wv-chev')}<span>2 members</span></div>`)
    fold(lead, [['running', 2]])
    const kidRows = KIDS.map((k) => wv.node(wv.row({ title: k.title, branch: k.branch, agent: k.agent, status: 'running', depth: 1 })))
    lead.after(...kidRows)
    kidRows.forEach((r, i) => fade(run, r, i * 90, 0))
    const grp = lead.parentNode, fl = lead.querySelector('.wv-fold')
    const top = lead.offsetTop + fl.offsetTop + 20, last = kidRows[kidRows.length - 1]
    grp.insertAdjacentHTML('beforeend', `<i class="wv-tree" style="top:${top}px;height:${last.offsetTop + 16 - top - 8}px"></i>`)
    kidRows.forEach((k) => grp.insertAdjacentHTML('beforeend', `<i class="wv-bend" style="top:${k.offsetTop + 8}px;height:9px"></i>`))
    setRow(lead, 'idle'); lead.querySelector('.wv-time')?.remove()
    const t1 = wv.text(col, 'Both sessions report back when they finish; this turn ends here.'); fade(run, t1)
    const st = wv.step(col, { ic: 'Split', text: 'Started 2 sessions: Login tests, Remove localStorage reads' }); fade(run, st, 120)
    // the composer gets the dispatch strip
    const old = cmp.el
    cmp = wv.composer(W.main, { strip: { kids: KIDS.map((k) => ({ agent: k.agent, state: 'running' })) } })
    old.remove(); fade(run, cmp.strip, 0, 8)
    follow(W.main)

    const ACT = [['Reading src/auth/login.ts', 'Editing login.test.ts', 'Running pnpm test login'], ['Searching localStorage', 'Editing src/store.ts', 'Running pnpm lint']]
    let s = 0, running = 2
    const state = ['running', 'running']
    run.every(1000, () => { s++; d.timer.textContent = clock(s); d.kids.forEach((k, i) => { if (state[i] === 'running') kidLabel(k, { state: 'running', time: clock(s), action: ACT[i][Math.min(2, Math.floor(s / 2))] }) }) })
    // packets keep flowing while they work: progress arrives at the dispatcher as each child moves on
    const finish = async (i, rep) => {
      state[i] = 'done'; running--
      kidLabel(d.kids[i], { state: 'done', time: clock(s), changes: rep.changes, reported: true })
      setRow(kidRows[i], 'done'); fold(lead, [['running', running], ['done', 2 - running]])
      ring(cmp.strip, i, 'done'); stripCount(cmp.strip, running)
      d.el.querySelector('.wv-counts').innerHTML = running ? `<span class="wv-cnt">${wv.glyph('running')}${running}</span>` : `<span class="wv-cnt" style="color:var(--done)">${wv.icon('Check', 14)}2</span>`
      await carry(run, d, i, `<span style="color:var(--done);display:inline-flex">${wv.icon('Check', 12)}</span>Report · ${wv.esc(rep.short)}`, { back: true, tone: 'done', dur: 950 })
      ping(d)
      const r = wv.report(col, { agent: rep.agent, title: rep.title, branch: rep.branch, changes: rep.changes, summary: rep.summary, time: rep.time })
      fade(run, r, 0, 12); follow(W.main)
    }
    await run.wait(4200)
    await finish(0, { agent: 'cursor', title: 'Login tests', short: '6 tests added', branch: 'you/login-tests', changes: '+64 −0', summary: 'Added 6 login tests; all pass. No app code changed.', time: '12:31' })
    await run.wait(2200)
    await finish(1, { agent: 'gemini', title: 'Remove localStorage reads', short: '6 reads removed', branch: 'you/cleanup', changes: '+12 −31', summary: 'Removed 6 localStorage reads in 3 files; lint is clean.', time: '12:32' })
    await run.wait(4000)
  }
}
})()
