import { STOP, EXP, GHOST } from './core.js'
import { wv } from './shell.js'

/* Formal drawings f3: PC2 (the board sorts itself by state) and PD2 (one window becomes many).
   Every surface is drawn with shell.js (wv), measured against the real app's e2e screenshots
   (overview/board-dark, board-overlay-*, split/restored). English labels come from the app's `en` messages. */
{
  const CSS = `
.f3-cols{position:absolute;left:16px;right:16px;top:40px;bottom:0}
.f3-ch{position:absolute;top:0;width:186px}
.f3-c{position:absolute;width:186px;transition:left .7s cubic-bezier(.6,0,.2,1),top .7s cubic-bezier(.6,0,.2,1),background-color .45s,box-shadow .25s;cursor:pointer}
.f3-c:hover,.f3-c.f3-hl{box-shadow:inset 0 0 0 1px var(--b3)}
.wv-row.f3-hl{background:var(--bg-hover)}
.f3-scrim{position:absolute;inset:0;background:#00000099;z-index:8}
.f3-win .wv-tile{z-index:9}
.f3-pane{bottom:auto!important;transition:left .55s cubic-bezier(.34,1.3,.5,1),top .55s cubic-bezier(.34,1.3,.5,1),width .55s cubic-bezier(.34,1.3,.5,1),height .55s cubic-bezier(.34,1.3,.5,1),opacity .3s}
.f3-pane .wv-hd{cursor:pointer}
.f3-drop{position:absolute;z-index:6;display:grid;place-items:center;border:2px solid #5ea1ff;border-radius:10px;background:#ffffff13;pointer-events:none;transition:left .18s,top .18s,width .18s,height .18s,opacity .18s}
.f3-hint{padding:6px 12px;border:1px solid var(--b2);border-radius:5px;background:#161619;box-shadow:0 8px 24px #00000080;color:var(--t1);font:500 13px/18px var(--ui);white-space:nowrap;pointer-events:none}
.f3-drag{position:absolute;left:0;top:0;z-index:60;display:flex;align-items:center;gap:8px;max-width:320px;padding:6px 12px 6px 8px;border:1px solid #ffffff1c;border-radius:5px;background:#131317;box-shadow:0 12px 32px #000000a0;color:#fff;font:500 14px/20px 'Google Sans Variable','Google Sans',Inter,system-ui,sans-serif;white-space:nowrap;pointer-events:none}
.f3-drag .f3-hint{position:absolute;left:0;top:40px}
.f3-row{cursor:grab}
.wv-term .f3g{color:#3dd68c}.wv-term .f3c{color:#4ccce6}.wv-term .f3y{color:#f2c230}.wv-term .f3r{color:#ff5c5c}.wv-term .f3p{color:#ff5fb0}.wv-term .f3d{color:var(--t3)}.wv-term .f3w{color:#fff;font-weight:500}
.f3-pane .wv-hd>*,.f3-w2 .wv-hd>*{flex:none}
.f3-pane .wv-hd .wv-ttl,.f3-w2 .wv-hd .wv-ttl{flex:0 0 auto;max-width:46%}
.f3-pane .wv-hd .wv-bra,.f3-w2 .wv-hd .wv-bra{flex:0 1 auto;min-width:0;overflow:hidden}
.f3-pane .wv-hd .wv-sp,.f3-w2 .wv-hd .wv-sp{flex:1 1 0;min-width:4px}
`
  const css = () => { if (!document.getElementById('f-3')) { const s = document.createElement('style'); s.id = 'f-3'; s.textContent = CSS; document.head.appendChild(s) } }

  /* ---------- PC2: the board sorts itself ---------- */
  const COLS = [['needs_you', 'Needs you'], ['error', 'Error'], ['done_unread', 'To review'], ['running', 'Running'], ['idle', 'Idle']]
  const CW = 186, GAP = 12
  const SESS = [
    { id: 'a', title: 'Auth cookies', project: 'acme-web', branch: 'jacob/auth-cookies', agent: 'claude', status: 'running', time: '3m', summary: 'Editing src/auth/session.ts', add: 42, del: 18 },
    { id: 'b', title: 'Token tests', project: 'acme-web', branch: 'jacob/token-tests', agent: 'codex', status: 'running', time: '5m', summary: 'Running pnpm vitest refresh', add: 88, del: 4 },
    { id: 'c', title: 'Checkout speed', project: 'acme-web', branch: 'jacob/checkout-perf', agent: 'cursor', status: 'running', time: '11m', summary: 'Running pnpm bench', add: 128, del: 35 },
    { id: 'e', title: 'Search index', project: 'acme-web', branch: 'jacob/search-index', agent: 'qwen', status: 'idle', time: '29m ago', summary: 'Idle', add: null },
    { id: 'f', title: 'Graph layout', project: 'terminal-reborn', branch: 'jacob/graph-layout', agent: 'kimi', status: 'running', time: '3m', summary: 'Reading src/git/graph.ts', add: 210, del: 12 },
    { id: 'g', title: 'Status groups', project: 'terminal-reborn', branch: 'jacob/status-groups', agent: 'gemini', status: 'done_unread', time: '1m ago', summary: 'Rows group by status now', add: 61, del: 4 },
    { id: 'h', title: 'Rate limiter', project: 'terminal-reborn', branch: 'jacob/rate-limit', agent: 'opencode', status: 'error', time: '2m ago', summary: 'pnpm build failed · 2 errors', add: 17, del: 3 },
  ]
  const cardData = (s) => ({ id: s.id, status: s.status, title: s.title, time: s.time, where: `${s.project} › ${s.branch}`, summary: s.summary, add: s.add, del: s.del })

  EXP.PC2 = {
    big: true, dur: 22,
    label: 'PC2 看板按状态归队',
    note: '<b>本质：</b>排序：同一批会话按「谁要你」排队。<b>出场：</b>侧栏的会话一行行飞进看板的五列；之后状态一变，卡片换列、换底色，列头数字、侧栏状态和「看板」角标一起变。<b>交互：</b>点等你的那张卡（不点就由光标点），它在看板上打开成浮层，回车同意，会话回到运行中。',
    async play(cv, run) {
      css()
      const S = SESS.map((s) => ({ ...s, t: 0 }))
      const win = wv.window(cv, {})
      win.el.classList.add('f3-win')
      const projects = ['acme-web', 'terminal-reborn'].map((p, i) => ({ name: p, colour: i ? 2 : 1, sessions: S.filter((s) => s.project === p).map((s) => ({ id: s.id, title: s.title, branch: s.branch, status: s.status, agent: s.agent, time: s.time.replace(' ago', '') })) }))
      const sb = wv.sidebar(win.side, { projects, board: true, boardBadge: ' ' })
      const badge = win.side.querySelector('.wv-ni[data-on] em')
      const hd = wv.boardHeader(win.main, { tab: 'Progress', summary: '' })
      const sum = hd.querySelector('.wv-sum')
      const area = wv.put(win.main, '<div class="f3-cols"></div>')
      const heads = COLS.map(([, label], i) => wv.put(area, `<div class="wv-bch f3-ch" style="left:${i * (CW + GAP)}px"><b>${label}</b><i>0</i></div>`))
      const cards = {}
      const colOf = (s) => (s.status === 'exited' ? 'idle' : wv.status(s.status))
      const layout = () => {
        const counts = {}
        for (const [k] of COLS) counts[k] = 0
        const ys = {}
        COLS.forEach(([k], ci) => {
          let y = 48
          const mine = S.filter((s) => cards[s.id] && colOf(s) === k).sort((a, b) => b.t - a.t)
          for (const s of mine) { const c = cards[s.id]; c.style.left = ci * (CW + GAP) + 'px'; c.style.top = y + 'px'; ys[s.id] = y; y += c.offsetHeight + 8 }
          counts[k] = mine.length
        })
        heads.forEach((hEl, i) => { hEl.querySelector('i').textContent = counts[COLS[i][0]] })
        const shown = S.filter((s) => cards[s.id])
        const waiting = shown.filter((s) => ['needs_you', 'error', 'done_unread'].includes(s.status))
        const order = { needs_you: 0, error: 1, done_unread: 2 }
        waiting.sort((a, b) => order[a.status] - order[b.status])
        badge.innerHTML = waiting.length ? `${wv.glyph(waiting[0].status)}${waiting.length}` : ''
        badge.style.display = waiting.length ? '' : 'none'
        sum.textContent = shown.length ? `${shown.length === 1 ? '1 session' : `${shown.length} sessions`}${waiting.length ? ` · ${waiting.length === 1 ? '1 needs you' : `${waiting.length} need you`}` : ''}` : ''
      }
      const rowOf = (id) => sb.rows.get(id)
      const paint = (s) => {
        const c = cards[s.id]
        if (c) { const n = wv.node(wv.boardCard(cardData(s))); c.dataset.c = n.dataset.c; c.innerHTML = n.innerHTML }
        const r = rowOf(s.id)
        r.dataset.s = s.status
        r.querySelector('.wv-gl').innerHTML = wv.glyph(s.status)
        r.toggleAttribute('data-att', s.status === 'needs_you')
        const tm = r.querySelector('.wv-time'); if (tm) tm.textContent = s.time.replace(' ago', '')
      }
      const set = (id, patch) => { const s = S.find((x) => x.id === id); Object.assign(s, patch); s.t = performance.now(); paint(s); layout() }
      layout()
      await run.wait(700)

      // entrance: each sidebar row sends its card to its column
      let tick = 1
      for (const s of S) {
        s.t = tick++ // keeps the arrival order: newest on top
        const c = wv.node(wv.boardCard(cardData(s))); c.classList.add('f3-c'); c.style.transition = 'none'
        area.appendChild(c); cards[s.id] = c
        layout()
        const r = rowOf(s.id), from = run.at(r), to = run.at(c)
        run.fx(c, [{ transform: `translate(${from.x - to.x}px,${from.y - to.y}px) scale(.5)`, opacity: 0 }, { opacity: 1, offset: .35 }, { transform: 'none', opacity: 1 }], { duration: 780, easing: 'cubic-bezier(.6,0,.2,1)' })
        run.fx(r, [{ background: '#ffffff1f' }, { background: '#ffffff00' }], { duration: 700 })
        run.on(c, 'pointerenter', () => r.classList.add('f3-hl'))
        run.on(c, 'pointerleave', () => r.classList.remove('f3-hl'))
        await run.wait(180)
      }
      await run.wait(900)
      Object.values(cards).forEach((c) => { c.style.transition = '' })

      // states change; cards move to their new column
      set('b', { status: 'done_unread', time: '<1m ago', summary: '9 tests added, all pass' }); await run.wait(1500)
      set('f', { status: 'error', time: '<1m ago', summary: 'pnpm build failed · 2 errors' }); await run.wait(1500)
      set('e', { status: 'running', time: '<1m', summary: 'Reading src/search/index.ts', add: 3, del: 0 }); await run.wait(1300)
      set('a', { status: 'needs_you', time: '<1m', summary: 'Needs an answer' })

      // open the waiting card on the board (overlay), answer it; the card takes a click as soon as it is waiting
      const card = cards.a
      const who = await run.act(card, { ms: 2600 })
      card.classList.remove('hot')
      const scrim = wv.put(win.el, '<div class="f3-scrim"></div>')
      run.fx(scrim, [{ opacity: 0 }, { opacity: 1 }], { duration: 260 })
      const lines = [
        '<span class="f3g">⏺</span> Update(prisma/schema.prisma)',
        '  ⎿  Updated <span class="f3w">prisma/schema.prisma</span> with 6 additions',
        '<span class="f3g">⏺</span> Update(src/auth/session.ts)',
        '  ⎿  Updated <span class="f3w">src/auth/session.ts</span> with 42 additions and 18 removals',
        '',
        ' <span class="f3w">Bash command</span>',
        '',
        '   pnpm prisma migrate dev --name signed_cookies',
        '   <span class="f3d">Apply the signed-cookie session migration</span>',
        '',
        ' Do you want to proceed?',
        ' <span class="f3c">❯ 1. Yes</span>',
        '   2. Yes, and don’t ask again for <span class="f3w">pnpm prisma</span> commands in this project',
        '   3. No, and tell Claude what to do differently <span class="f3d">(esc)</span>',
      ]
      const t = wv.tile(win.el, { x: 48, y: 32, w: 1184, h: 704, status: 'needs_you', title: 'Auth cookies', path: 'acme-web › jacob/auth-cookies', state: 'Needs you · waiting <1m', sideBySide: true, lines })
      const r0 = run.at(card)
      run.fx(t.el, [{ transform: `translate(${r0.x - 640}px,${r0.y - 384}px) scale(.16)`, opacity: 0 }, { opacity: 1, offset: .4 }, { transform: 'none', opacity: 1 }], { duration: 520, easing: 'cubic-bezier(.2,.7,.2,1)' })
      await run.wait(who === 'you' ? 900 : 1100)
      await run.press(['↵'], 600, 560, 'enter')
      t.term.innerHTML = lines.slice(0, 4).join('\n') + '\n' + [
        '<span class="f3g">⏺</span> Bash(pnpm prisma migrate dev --name signed_cookies)',
        '  ⎿  Applying migration `20261204_signed_cookies`',
        '     <span class="f3g">Your database is now in sync with your schema.</span>',
        '',
        '<span class="f3p">✻</span> Updating the cookie tests… <span class="f3d">(esc to interrupt)</span>',
      ].join('\n')
      t.bar.firstElementChild.outerHTML = wv.glyph('running')
      t.bar.querySelector('.wv-st').textContent = 'Running · <1m'
      set('a', { status: 'running', time: '<1m', summary: 'Updating the cookie tests' })
      await run.wait(1500)
      await run.act(t.bar.querySelector('.wv-ib'), { ms: 700 })
      run.fx(t.el, [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'scale(.97)' }], { duration: 260 })
      await run.anim(scrim, [{ opacity: 1 }, { opacity: 0 }], { duration: 280 })
      t.el.remove(); scrim.remove()
      await run.wait(900)

      set('f', { status: 'running', time: '<1m', summary: 'Retrying with lane offsets' }); await run.wait(1500)
      set('c', { status: 'done_unread', time: '<1m ago', summary: 'p95 412ms → 188ms' }); await run.wait(1500)
      set('h', { status: 'running', time: '<1m', summary: 'Fixing the two type errors' }); await run.wait(2600)
    },
  }

  /* ---------- PD2: one window becomes many ---------- */
  const TL = {
    claude: ['<span class="f3w">❯</span> migrate sessions to signed cookies', '<span class="f3g">⏺</span> Read(src/auth/session.ts)', '  ⎿  Read 84 lines', '<span class="f3g">⏺</span> Update(src/auth/session.ts)', '  ⎿  Updated with <span class="f3g">42</span> additions and <span class="f3r">18</span> removals', '<span class="f3g">⏺</span> Bash(pnpm test auth)', '  ⎿  <span class="f3g">14 passed</span>', '<span class="f3p">✻</span> Writing the migration… <span class="f3d">(esc to interrupt)</span>'],
    codex: ['<span class="f3d">›</span> add tests for refresh tokens', '<span class="f3w">•</span> Explored', '  └ Read refresh.ts, session.ts', '<span class="f3w">•</span> Ran pnpm vitest refresh', '  └ <span class="f3g">9 passed</span> in 1.42s', '<span class="f3w">•</span> Edited src/auth/refresh.test.ts <span class="f3g">(+88</span> <span class="f3r">-4)</span>', '<span class="f3d">•</span> Working <span class="f3d">(12s • esc to interrupt)</span>'],
    gemini: ['<span class="f3c">></span> remove localStorage reads', '<span class="f3g">✓</span>  SearchText  \'localStorage\' within src', '<span class="f3g">✓</span>  ReadFile  src/store.ts', '<span class="f3g">✓</span>  Edit  src/store.ts', '<span class="f3g">✓</span>  Edit  src/hooks/useAuth.ts', '<span class="f3g">✓</span>  Shell  pnpm lint', '   <span class="f3d">0 problems</span>'],
    cursor: ['<span class="f3w">→</span> speed up checkout', '<span class="f3d">⬢</span> Read checkout/cart.ts', '<span class="f3d">⬢</span> Edited 3 files', '<span class="f3d">⬢</span> $ pnpm bench checkout', '  p95 412ms → <span class="f3g">188ms</span>', '<span class="f3d">⬢</span> Thinking…'],
    kimi: ['<span class="f3c">></span> fix the graph layout overlap', '<span class="f3w">•</span> ReadFile graph/layout.ts', '<span class="f3w">•</span> Shell pnpm build', '  <span class="f3r">2 errors</span>', '<span class="f3w">•</span> Retrying with lane offsets…', '<span class="f3w">•</span> Shell pnpm build', '  <span class="f3g">built in 1.84s</span>'],
  }
  const PS = [
    { id: 'a', title: 'Auth cookies', branch: 'jacob/auth-cookies', agent: 'claude', status: 'running', time: '4m' },
    { id: 'b', title: 'Token tests', branch: 'jacob/token-tests', agent: 'codex', status: 'running', time: '12m' },
    { id: 'c', title: 'Drop localStorage', branch: 'jacob/cleanup', agent: 'gemini', status: 'running', time: '2m' },
    { id: 'd', title: 'Checkout speed', branch: 'jacob/checkout-perf', agent: 'cursor', status: 'running', time: '6m' },
    { id: 'e', title: 'Graph layout', branch: 'jacob/graph-layout', agent: 'kimi', status: 'running', time: '3m' },
  ]

  EXP.PD2 = {
    big: true, dur: 25,
    label: 'PD2 一扇窗变很多扇',
    note: '<b>本质：</b>一个人同时盯好几件事：主区按需要一分再分，最后一格被拖出窗口，成了第二个窗口。<b>出场：</b>侧栏的会话被拖进主区，落点那一块亮起「Release to show this session here」，松手后格子让开、新会话的卡片带着自己的会话头和终端弹出来，侧栏对应的行亮起；四格之后，右下那格的会话名被拖到窗口外，「Release to open in a new window」，它在松手处成了只有一格的新窗口。<b>交互：</b>点任一格的会话头，它成为键盘所在的那一格（工具栏跟过去）；也可以自己把侧栏的会话拖进任一格的上下左右。',
    async play(cv, run) {
      css()
      const win = wv.window(cv, {})
      const sb = wv.sidebar(win.side, { projects: [{ name: 'acme-web', colour: 1, sessions: PS.map((s, i) => ({ ...s, selected: i === 0 })) }] })
      const AREA = { x: 264, y: 6, w: 1010, h: 756 }, G = 6
      const panes = []
      let focus = null
      const head = (p) => {
        p.card.querySelector('.wv-hd')?.remove()
        const s = p.s
        const h = focus === p
          ? wv.header(p.card, { title: s.title, branch: s.branch, git: 'Commit', close: panes.length > 1 })
          : wv.header(p.card, { title: s.title, branch: s.branch, git: null, tools: false, extra: `<span class="wv-sp"></span><span class="wv-tools"><span class="wv-ib">${wv.icon('Ellipsis')}</span><span class="wv-ib">${wv.icon('X')}</span></span>` })
        p.card.insertBefore(h.el, p.card.firstChild)
        p.head = h.el
        run.on(h.el, 'pointerdown', () => setFocus(p))
      }
      const setFocus = (p) => { focus = p; panes.forEach(head) }
      const place = (p) => Object.assign(p.card.style, { left: p.r[0] + 'px', top: p.r[1] + 'px', width: p.r[2] + 'px', height: p.r[3] + 'px', right: 'auto' })
      const mkPane = (s, r, card) => {
        card = card || wv.put(win.el, '<div class="wv-card"></div>')
        card.classList.add('f3-pane')
        const p = { s, r, card }
        p.term = wv.terminal(card, { lines: [] })
        const L = TL[s.agent]; let i = 0
        const tickT = () => { p.term.insertAdjacentHTML('beforeend', (p.term.innerHTML ? '\n' : '') + L[i++ % L.length]); while (p.term.scrollHeight > p.term.clientHeight + 2 && p.term.innerHTML.includes('\n')) p.term.innerHTML = p.term.innerHTML.slice(p.term.innerHTML.indexOf('\n') + 1) }
        for (let j = 0; j < 4; j++) tickT()
        run.every(620 + Math.random() * 380, tickT)
        place(p); panes.push(p)
        const row = sb.rows.get(s.id); row.classList.add('sel')
        run.fx(row, [{ clipPath: 'inset(0 50% 0 50% round 10px)' }, { clipPath: 'inset(0 0 0 0 round 10px)' }], { duration: 520, easing: 'cubic-bezier(.34,1.3,.5,1)' })
        return p
      }
      const p0 = mkPane(PS[0], [AREA.x, AREA.y, AREA.w, AREA.h], win.main)
      setFocus(p0)
      const used = new Set(['a'])

      const halves = (r, side) => {
        const [x, y, w, h] = r
        const a = (w - G) / 2, b = (h - G) / 2
        return {
          left: [[x + a + G, y, a, h], [x, y, a, h]], right: [[x, y, a, h], [x + a + G, y, a, h]],
          top: [[x, y + b + G, w, b], [x, y, w, b]], bottom: [[x, y, w, b], [x, y + b + G, w, b]],
        }[side]
      }
      const drop = wv.put(win.el, '<div class="f3-drop" style="opacity:0"><span class="f3-hint">Release to show this session here</span></div>')
      const showDrop = (z) => {
        if (!z) { drop.style.opacity = 0; return }
        const n = halves(panes[z.pi].r, z.side)[1], I = 8
        Object.assign(drop.style, { left: n[0] + I + 'px', top: n[1] + I + 'px', width: n[2] - 2 * I + 'px', height: n[3] - 2 * I + 'px', opacity: 1 })
      }
      const split = (s, z) => {
        const p = panes[z.pi], [keep, n] = halves(p.r, z.side)
        p.r = keep; place(p)
        const np = mkPane(s, n)
        const d = { left: [-40, 0], right: [40, 0], top: [0, -40], bottom: [0, 40] }[z.side]
        run.fx(np.card, [{ opacity: 0, transform: `translate(${d[0]}px,${d[1]}px) scale(.97)` }, { opacity: 1, transform: 'none' }], { duration: 540, easing: 'cubic-bezier(.34,1.3,.5,1)', fill: 'none' })
        used.add(s.id); setFocus(np); showDrop(null)
      }
      const zoneAt = (x, y) => {
        for (const [pi, p] of panes.entries()) {
          const [px, py, pw, ph] = p.r
          if (x < px || y < py || x > px + pw || y > py + ph) continue
          const fx = (x - px) / pw, fy = (y - py) / ph
          const side = [['left', fx], ['right', 1 - fx], ['top', fy], ['bottom', 1 - fy]].sort((a, b) => a[1] - b[1])[0][0]
          return { pi, side }
        }
        return null
      }
      const chip = (s) => run.add(`<div class="f3-drag">${wv.mark(s.agent, 16)}<span>${s.title}</span></div>`)
      const cvXY = (e) => { const c = cv.getBoundingClientRect(), k = c.width / cv.offsetWidth; return [(e.clientX - c.left) / k, (e.clientY - c.top) / k] }

      // the visitor can drag a sidebar row into any pane
      let userDrop = null, tearing = false
      sb.rows.forEach((row) => row.classList.add('f3-row'))
      run.on(win.side, 'pointerdown', (e) => {
        const row = e.target.closest('.wv-row'); if (!row || tearing) return
        const s = PS.find((x) => x.id === row.dataset.id); if (!s || used.has(s.id) || panes.length >= 4) return
        e.preventDefault()
        const ch = chip(s)
        const move = (ev) => { const [x, y] = cvXY(ev); ch.style.transform = `translate(${x + 12}px,${y + 12}px)`; showDrop(zoneAt(x, y)) }
        const up = (ev) => { removeEventListener('pointermove', move); removeEventListener('pointerup', up); ch.remove(); const z = zoneAt(...cvXY(ev)); showDrop(null); if (z && panes.length < 4 && !used.has(s.id)) { split(s, z); userDrop?.() } }
        move(e); addEventListener('pointermove', move); addEventListener('pointerup', up)
        run.cleanups.push(() => { removeEventListener('pointermove', move); removeEventListener('pointerup', up) })
      })

      const ghost = () => run.ghostEl || (run.ghostEl = run.add(GHOST))
      const glide = async (el, from, to, ms, each) => {
        const t0 = performance.now()
        await new Promise((res, rej) => {
          const f = (now) => {
            if (!run.alive) return rej(STOP)
            const q = Math.min(1, (now - t0) / ms), e = q < .5 ? 2 * q * q : 1 - (-2 * q + 2) ** 2 / 2
            const x = from.x + (to.x - from.x) * e, y = from.y + (to.y - from.y) * e - Math.sin(q * Math.PI) * 40
            el.forEach((n, i) => { n.style.transform = `translate(${x + (i ? 12 : 0)}px,${y + (i ? 12 : 0)}px)` })
            each?.(x, y, q)
            if (q < 1) requestAnimationFrame(f); else res()
          }
          requestAnimationFrame(f)
        })
      }

      await run.wait(900)
      const script = [['b', 0, 'right'], ['c', 1, 'bottom'], ['d', 0, 'bottom']]
      for (const [id, pi, side] of script) {
        if (panes.length >= 4) break
        const s = PS.find((x) => x.id === id)
        if (used.has(id)) continue
        const who = await Promise.race([new Promise((r) => { userDrop = () => r('you') }), run.wait(1500).then(() => 'ghost')]); run.check()
        if (who === 'you') { await run.wait(700); continue }
        const p = panes[pi]; if (!p) continue
        const row = sb.rows.get(id), a = run.at(row)
        const g = ghost()
        await run.anim(g, [{ transform: `translate(${run.ghostAt?.x ?? 900}px,${run.ghostAt?.y ?? 600}px)` }, { transform: `translate(${a.l + 60}px,${a.y}px)` }], { duration: 600 })
        g.getAnimations().forEach((an) => an.cancel())
        const ch = chip(s)
        const [x, y, w, h] = p.r
        const to = { x: x + { left: w * .18, right: w * .82, top: w / 2, bottom: w / 2 }[side], y: y + { top: h * .18, bottom: h * .82, left: h / 2, right: h / 2 }[side] }
        await glide([g, ch], { x: a.l + 60, y: a.y }, to, 1000, (_, __, q) => { if (q > .55) showDrop({ pi, side }) })
        run.ghostAt = to
        await run.wait(380); ch.remove(); split(s, { pi, side })
        await run.wait(1300)
      }
      userDrop = null

      // the keyboard moves between panes: the toolbar follows
      await run.wait(400)
      const target = panes[0]
      await run.act(target.head.querySelector('.wv-ttl'), { ms: 1300 })
      setFocus(target)
      await run.wait(1500)

      // tear the bottom-right pane out into its own window
      tearing = true
      const br = panes.reduce((m, p) => (p.r[0] + p.r[1] > m.r[0] + m.r[1] ? p : m), panes[0])
      const K = .62
      win.el.style.transformOrigin = '0 50%'
      await run.anim(win.el, [{ transform: 'none' }, { transform: `translate(24px,0) scale(${K})` }], { duration: 800, easing: 'cubic-bezier(.6,0,.2,1)' })
      const tt = run.at(br.head.querySelector('.wv-ttl'))
      const g = ghost()
      await run.anim(g, [{ transform: `translate(${run.ghostAt ? 24 + run.ghostAt.x * K : 700}px,${run.ghostAt ? 384 + (run.ghostAt.y - 384) * K : 500}px)` }, { transform: `translate(${tt.x}px,${tt.y}px)` }], { duration: 600 })
      g.getAnimations().forEach((an) => an.cancel())
      const ch = chip(br.s)
      const hint = wv.put(ch, '<span class="f3-hint" style="opacity:0">Release to open in a new window</span>')
      const out = { x: 1000, y: 260 }
      const winRight = 24 + 1280 * K
      await glide([g, ch], { x: tt.x, y: tt.y }, out, 1100, (x) => { hint.style.opacity = x > winRight ? 1 : 0; br.card.style.opacity = x > winRight ? .35 : 1 })
      run.ghostAt = null
      await run.wait(450)
      ch.remove()
      // the rest of the grid closes the gap
      const others = panes.filter((p) => p !== br)
      const above = others.find((p) => p.r[0] === br.r[0] && p.r[1] < br.r[1])
      if (above) { above.r = [above.r[0], above.r[1], above.r[2], above.r[3] + G + br.r[3]]; place(above) }
      br.card.style.opacity = 0
      setTimeout(() => br.card.remove(), 320)
      sb.rows.get(br.s.id).classList.remove('sel')
      // the new window: one pane, sidebar collapsed (PRD F20 · 多窗口)
      const W2 = { w: 440, h: 330 }
      const w2 = wv.window(cv, { x: out.x - 170, y: out.y - 22, w: W2.w, h: W2.h, sidebar: false })
      w2.el.style.zIndex = 20
      w2.el.classList.add('f3-w2')
      const h2 = wv.header(w2.main, { title: br.s.title, branch: br.s.branch, git: 'Commit', tools: false })
      h2.el.style.paddingLeft = '72px'
      w2.main.style.top = '6px'
      const t2 = wv.terminal(w2.main, { lines: [] }); t2.innerHTML = br.term.innerHTML
      const L = TL[br.s.agent]; let li = 0
      run.every(700, () => { t2.insertAdjacentHTML('beforeend', '\n' + L[li++ % L.length]); while (t2.scrollHeight > t2.clientHeight + 2 && t2.innerHTML.includes('\n')) t2.innerHTML = t2.innerHTML.slice(t2.innerHTML.indexOf('\n') + 1) })
      run.fx(w2.el, [{ opacity: 0, transform: 'translate(-30px,10px) scale(.92)' }, { opacity: 1, transform: 'none' }], { duration: 520, easing: 'cubic-bezier(.34,1.3,.5,1)' })
      run.fx(g, [{ opacity: 1 }, { opacity: 0 }], { duration: 300, delay: 400 })
      await run.wait(3400)
    },
  }
}
