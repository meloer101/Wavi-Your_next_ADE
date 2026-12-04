import { STOP, EXP, GHOST } from './core.js'
import { wv } from './shell.js'

/* Formal drawings, fork f2: PB2 (a Claude Code agent team under the lead's terminal) and PF3 (one session drawn as
   terminal or as chat). Windows come from shell.js (wv.*), drawn from the real app; the team strip follows
   src/renderer/team/TeamStrip.tsx + .module.css (Figma 83″B / 83′C), the chat from src/renderer/gui (Feed, Cards). */
;(() => {
  if (document.getElementById('f-2')) return
  const silver = 'background:linear-gradient(180deg,#ffffff 0%,#f2f4f8 12%,#d3d7df 40%,#8e94a1 50%,#c4c8d1 57%,#eceef2 80%,#ffffff 91%,#b2b7c1 100%);border:1px solid #ffffffd9;box-shadow:inset 0 1px 0 #fff,inset 0 -6px 10px -6px #5d6472aa,0 2px 0 #6f7480,0 3px 0 #3b3e46,0 10px 26px -6px #000c,0 0 22px -8px #dfe6ff66'
  document.head.insertAdjacentHTML('beforeend', `<style id="f-2">
/* TeamStrip.module.css: a card under the lead's terminal, as wide as it, --card-gap below it */
.f2-strip{position:absolute;left:264px;right:6px;bottom:6px;display:flex;flex-direction:column;padding:8px 12px 8px 16px;border:1px solid var(--b2);border-radius:10px;background:var(--bg-raised);box-shadow:0 1px 3px #00000059;overflow:hidden;z-index:2}
.f2-head{flex:none;display:flex;align-items:center;gap:8px;height:28px;color:var(--t1)}
.f2-head .f2-ttl{font:500 14px/20px var(--ui);white-space:nowrap}
.f2-cnt{display:inline-flex;align-items:center;gap:4px;font:400 13px/18px var(--ui);color:var(--t2)}
.f2-cnt svg{width:12px;height:12px}
.f2-ask{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font:400 13px/18px var(--ui);color:var(--attention)}
.f2-go{flex:none;height:20px;padding:0 8px;border-radius:5px;background:var(--bg-hover);font:400 13px/20px var(--ui);color:var(--t1);cursor:pointer}
.f2-go:hover{background:var(--bg-selected)}
.f2-tog{flex:none;display:grid;place-items:center;width:20px;height:20px;border-radius:5px;color:var(--t2);cursor:pointer}
.f2-tog:hover{background:var(--bg-hover);color:var(--t1)}
.f2-strip[data-open=false] .f2-tog svg{transform:rotate(180deg)}
.f2-lanes{display:flex;flex-direction:column;padding-top:8px}
.f2-grid{position:relative;display:grid;grid-template-columns:210px minmax(0,1fr);column-gap:20px}
.f2-who{display:flex;flex-direction:column;gap:2px;height:46px;min-width:0}
.f2-line{display:flex;align-items:center;gap:6px;height:20px;min-width:0}
.f2-line svg.wv-g{width:12px;height:12px;flex:none}
.f2-name{font:400 14px/20px var(--ui);color:var(--t1);white-space:nowrap;transition:color .3s}
.f2-model{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font:400 12px/16px var(--mono);color:var(--t3)}
.f2-prog{overflow:hidden;padding-left:18px;text-overflow:ellipsis;white-space:nowrap;font:400 13px/18px var(--ui);color:var(--t2)}
.f2-prog[data-att=true]{color:var(--attention)}
.f2-axis{position:relative;min-width:0;cursor:col-resize}
.f2-axis svg{display:block;overflow:visible}
.f2-lab{position:absolute;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font:400 13px/18px var(--ui);color:var(--t3);pointer-events:none}
.f2-lab[data-latest=true]{color:var(--t1)}
.f2-ticks{position:relative;height:16px;margin-top:4px;margin-left:230px;font:400 13px/16px var(--ui);color:var(--t3)}
.f2-ticks>span{position:absolute;top:0;transform:translateX(-50%);white-space:nowrap}
.f2-ticks>span:first-child{transform:none}.f2-ticks>span:last-child{transform:translateX(-100%)}
.f2-cur{position:absolute;top:0;width:1px;background:#ffffff80;pointer-events:none}
.f2-cur b{position:absolute;top:-22px;transform:translateX(-50%);padding:1px 6px;border-radius:4px;background:#ffffff;color:#0d0d10;font:500 11px/16px var(--mono);white-space:nowrap}
.f2-term{position:absolute;left:0;right:0;top:36px;bottom:0;padding:12px 16px;font:400 13px/20px var(--mono);color:var(--term);white-space:pre;overflow:hidden}
:is(.f2-term,.f2-tl) .d{color:var(--t3)}:is(.f2-term,.f2-tl) .s{color:var(--t2)}:is(.f2-term,.f2-tl) .f2g{color:#3dd68c}:is(.f2-term,.f2-tl) .r{color:#ff5c5c}:is(.f2-term,.f2-tl) .p{color:#b98af0}:is(.f2-term,.f2-tl) .w{color:#fff;font-weight:600}
.f2-term .cur{display:inline-block;width:8px;height:16px;vertical-align:-3px;background:var(--term)}
.f2-rule{color:var(--t4)}
/* PF3: two renderings of one session, split by a silver handle */
.f2-layer{position:absolute;left:0;right:0;top:36px;bottom:0;overflow:hidden}
.f2-tl{position:absolute;left:16px;font:400 13px/20px var(--mono);color:var(--term);white-space:pre}
.f2-col{position:absolute;top:0;bottom:0}
.f2-col>*{position:absolute;left:0;right:0}
.f2-col .wv-txt,.f2-col .wv-step>span{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f2-sumrow{display:flex;align-items:center;gap:8px;height:20px;font:400 13px/20px var(--ui);color:var(--t3);white-space:nowrap;min-width:0}
.f2-sumrow .f2-st{overflow:hidden;text-overflow:ellipsis}
.f2-sumrow .a{color:var(--add);font:400 12px/16px var(--mono)}.f2-sumrow .x{color:var(--del);font:400 12px/16px var(--mono)}
.f2-card{display:flex;flex-direction:column;gap:10px;padding:12px 12px 12px 16px;border-radius:10px;background:var(--bg-section)}
.f2-card header{display:flex;align-items:center;gap:8px}
.f2-card h4{margin:0;font:500 14px/20px var(--ui);color:var(--t1);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f2-card pre{margin:0;padding:8px 10px;border-radius:5px;background:#070708;font:400 12px/20px var(--mono);color:var(--t1);white-space:pre;overflow:hidden;text-overflow:ellipsis}
.f2-acts{display:flex;justify-content:flex-end;gap:8px}
.f2-b{display:inline-flex;align-items:center;gap:8px;height:28px;padding:0 12px;border:1px solid var(--b2);border-radius:5px;font:500 14px/20px var(--ui);color:var(--t1);white-space:nowrap}
.f2-b i{font:400 12px/16px var(--mono);font-style:normal;color:var(--t3)}
.f2-b[data-primary]{border-color:transparent;background:#ededed;color:#0d0d10;box-shadow:inset 0 1px 0 #fff}
.f2-b[data-primary] i{color:inherit;opacity:.55}
.f2-hd{position:absolute;top:36px;bottom:0;width:0;z-index:12}
.f2-hd>*{position:absolute}
.f2-hd .f2-ln{left:-1px;top:0;bottom:0;width:2px;background:linear-gradient(#fff0,#ffffffd0 10%,#ffffffd0 90%,#fff0);box-shadow:0 0 14px #dfe6ff99}
.f2-hd .f2-hit{left:-14px;top:0;bottom:0;width:28px;cursor:ew-resize;touch-action:none}
.f2-knob{left:-19px;width:38px;height:58px;border-radius:19px;display:flex;gap:5px;align-items:center;justify-content:center;cursor:ew-resize;touch-action:none;${silver}}
.f2-knob i{width:2px;height:14px;border-radius:1px;background:#5d6472;box-shadow:1px 0 0 #fff}
.f2-tag{position:absolute;top:8px;height:22px;padding:0 9px;border-radius:5px;background:var(--bg-section);box-shadow:inset 0 0 0 1px var(--b2);font:500 12px/22px var(--ui);color:var(--t2);white-space:nowrap;z-index:13;transition:opacity .2s}
.f2-fan{position:absolute;left:0;top:36px;overflow:visible;pointer-events:none;z-index:11;transition:opacity .2s}
</style>`)
})()

/** rAF tween on a number; resolves false early when `stop()` turns true */
const f2Tween = (run, from, to, dur, f, stop = () => false) => new Promise((res, rej) => {
  const t0 = performance.now()
  const step = (now) => {
    if (!run.alive) return rej(STOP)
    if (stop()) return res(false)
    const p = Math.min(1, (now - t0) / dur), e = p < .5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2
    f(from + (to - from) * e)
    if (p < 1) requestAnimationFrame(step); else res(true)
  }
  requestAnimationFrame(step)
})
/** design px of a pointer event inside the canvas */
const f2Pt = (cv, e) => { const c = cv.getBoundingClientRect(), k = c.width / cv.offsetWidth; return { x: (e.clientX - c.left) / k, y: (e.clientY - c.top) / k } }
/** move the ghost cursor to a design point */
const f2Ghost = async (run, p, dur = 600) => {
  const g = run.ghostEl || (run.ghostEl = run.add(GHOST))
  const from = run.ghostAt || { x: p.x + 160, y: p.y + 120 }
  g.style.opacity = 1
  await run.anim(g, [{ transform: `translate(${from.x}px,${from.y}px)` }, { transform: `translate(${p.x}px,${p.y}px)` }], { duration: dur })
  run.ghostAt = p
  return g
}

/** fade the ghost out and forget it, so the next act() draws a fresh one */
const f2Hide = async (run) => {
  const g = run.ghostEl; if (!g) return
  await run.anim(g, [{ opacity: 1 }, { opacity: 0 }], { duration: 240 })
  g.remove(); run.ghostEl = null; run.ghostAt = null
}

/* ================= PB2 · agent team ================= */
EXP.PB2 = {
  big: true,
  dur: 30,
  label: 'PB2 队伍里的消息流转',
  note: '<b>本质：</b>Claude Code 的 agent team：谁把什么交给了谁。<b>出场：</b>lead 的终端开出四个队友，终端卡片下面的队伍条展开成泳道，时间从左往右走，每条消息是一支从发出者竖到接收者的箭头，标签落在箭头头部前，接收者那条道随之亮起；docs 要确认时整条道和侧栏变成等你处理，收起后「Go to it」把键盘交回 lead 的终端。<b>交互：</b>鼠标在泳道上左右移动，回看任一时刻。',
  async play(cv, run) {
    // ---- the team over 12 minutes (Figma 83″B's scene, the e2e session-meta 「agent team」 times) ----
    const M = [
      { name: 'lead', model: 'Opus 5.5', spans: [[0, .45, 'working'], [.75, 1.05, 'working']], acts: [[0, 'Working']] },
      { name: 'coder', model: 'Sonnet 5.5', spans: [[.3, 3.8, 'working'], [5.6, 8.7, 'working']], acts: [[0, 'Editing src/pay/refund.ts']] },
      { name: 'reviewer', model: 'Opus 5.5', spans: [[3.9, 5.5, 'working'], [8.8, 10.4, 'working']], acts: [[0, 'Reading refund.ts']] },
      { name: 'tester', model: 'Haiku 5.5', spans: [[10.5, null, 'working']], acts: [[0, 'Running pnpm test pay']] },
      { name: 'docs', model: 'Haiku 5.5', spans: [[1.05, 2.1, 'working'], [11.2, null, 'asking']], acts: [[0, 'Reading src/pay/api.ts'], [11, 'Confirm: Editing docs/pay.md']] },
    ]
    const MSG = [
      [.2, 0, 1, 'Split refunds by order'], [.9, 0, 4, 'Document the API once it’s set'], [3.8, 1, 2, 'Version 1 is ready'],
      [5.5, 2, 1, 'Back: partial refunds not handled'], [8.7, 1, 2, 'Version 2 is ready'], [10.4, 2, 3, 'Approved, run the suite'],
    ]
    const END = 12
    const stateAt = (m, t) => { for (const [a, b, k] of m.spans) if (t >= a && (b === null || t < b)) return k; return 'idle' }
    const actAt = (m, t) => { let s = 'Working'; for (const [a, w] of m.acts) if (t >= a) s = w; return s }
    const G = { working: 'running', asking: 'needs_you', idle: 'idle' }

    // ---- window ----
    const W = wv.window(cv, { x: 0, y: 0, w: 1280, h: 768 })
    const counts = (t) => { const c = { working: 0, asking: 0, idle: 0 }; M.slice(1).forEach(m => c[stateAt(m, t)]++); return c }
    const sb = wv.sidebar(W.side, {
      projects: [
        { name: 'acme-web', colour: 1, sessions: [
          { id: 'lead', title: 'Refunds by order', branch: 'jacob/refunds', status: 'running', agent: 'claude', time: '12m', selected: true, members: { n: 4, counts: [] } },
          { title: 'Checkout performance', branch: 'jacob/checkout-perf', status: 'running', agent: 'codex', time: '9m' },
          { title: 'Fix mobile nav jitter', branch: 'jacob/mobile-nav', status: 'done', agent: 'gemini', time: '21m' },
          { title: 'Git graph layout', branch: 'jacob/graph-layout', status: 'error', agent: 'claude', time: '34m' },
        ] },
        { name: 'wavi-site', colour: 2, sessions: [
          { title: 'Pricing page copy', branch: 'jacob/pricing', status: 'idle', agent: 'opencode', time: '1h' },
        ] },
      ],
    })
    const leadRow = sb.rows.get('lead')
    const setLead = (s) => {
      leadRow.dataset.s = wv.status(s); leadRow.toggleAttribute('data-att', s === 'needs_you')
      leadRow.querySelector('.wv-gl').innerHTML = wv.glyph(s)
    }
    const fold = leadRow.querySelector('.wv-fold')
    const setFold = (t) => {
      const c = counts(t)
      fold.querySelectorAll('.wv-cnt').forEach(e => e.remove())
      fold.insertAdjacentHTML('beforeend', [['asking', 'needs_you'], ['working', 'running'], ['idle', 'idle']].filter(([k]) => c[k]).map(([k, g]) => `<span class="wv-cnt">${wv.glyph(g)}${c[k]}</span>`).join(''))
    }
    wv.header(W.main, { title: 'Refunds by order', branch: 'jacob/refunds', git: 'Commit' })

    // ---- the lead's terminal: Claude Code ----
    const term = run.add('<div class="f2-term"></div>', W.main)
    const T = [
      '<span class="s">&gt; Split refunds by order. Make a team: a coder, a reviewer, a tester and docs.</span>',
      '',
      '⏺ I’ll set up a team of four and hand out the work.',
      '',
      '<span class="f2g">⏺</span> <span class="w">Agent</span>(coder · Sonnet 5.5)',
      '<span class="f2g">⏺</span> <span class="w">Agent</span>(reviewer · Opus 5.5)',
      '<span class="f2g">⏺</span> <span class="w">Agent</span>(tester · Haiku 5.5)',
      '<span class="f2g">⏺</span> <span class="w">Agent</span>(docs · Haiku 5.5)',
      '<span class="d">  ⎿  4 teammates spawned</span>',
      '',
      '<span class="f2g">⏺</span> <span class="w">SendMessage</span>(coder)',
      '<span class="d">  ⎿  Split refunds by order</span>',
      '<span class="f2g">⏺</span> <span class="w">SendMessage</span>(docs)',
      '<span class="d">  ⎿  Document the API once it’s set</span>',
    ]
    const RULE = '<span class="f2-rule">' + '─'.repeat(124) + '</span>'
    const INPUT = [RULE, '<span class="s">&gt;</span> <span class="cur"></span>', RULE, '<span class="d">  ⏵⏵ accept edits on (shift+tab to cycle)</span>']
    const ASK = [RULE, ' <span class="w">Edit file</span>  <span class="d">docs</span>', ' docs/pay.md', '', ' Do you want to make this edit to pay.md?', ' <span class="p">❯</span> <span class="p">1. Yes</span>', '   2. Yes, allow all edits during this session <span class="d">(shift+tab)</span>', '   3. No, and tell Claude what to do differently <span class="d">(esc)</span>']
    let shown = 0, bottom = INPUT
    const paint = () => {
      const body = T.slice(0, shown), rows = Math.floor((term.clientHeight - 24) / 20)
      // the TUI keeps its prompt at the bottom and scrolls the transcript up when they no longer fit
      const pad = Math.max(1, rows - body.length - bottom.length)
      term.innerHTML = [...body, ...Array(pad).fill(''), ...bottom].slice(-rows).join('\n')
    }

    // ---- the team strip (TeamStrip.tsx) ----
    const LANE = 46, LINE = 9, AW = 1280 - 264 - 6 - 2 - 16 - 12 - 230
    const strip = run.add(`<div class="f2-strip" data-open="true" style="height:58px">
      <div class="f2-head">${wv.icon('Users', 16)}<span class="f2-ttl">Team · 4 members</span><span class="f2-cnts" style="display:inline-flex;gap:8px"></span><span class="wv-sp"></span><span class="f2-fold" style="display:none;align-items:center;gap:8px;min-width:0"><span class="f2-ask"></span><span class="f2-go">Go to it</span></span><span class="f2-tog" role="button" aria-label="Collapse team">${wv.icon('ChevronDown', 16)}</span></div>
      <div class="f2-lanes"><div class="f2-grid"><div class="f2-names"></div><div class="f2-axis"><svg width="${AW}" height="${M.length * LANE}"></svg></div></div><div class="f2-ticks"><span></span><span style="left:50%"></span><span style="left:100%">now</span></div></div></div>`, W.el)
    const OPEN_H = 8 + 28 + 8 + M.length * LANE + 4 + 16 + 8 + 2, FOLD_H = 8 + 28 + 8 + 2
    const names = strip.querySelector('.f2-names'), axis = strip.querySelector('.f2-axis'), svg = axis.querySelector('svg')
    const ticks = strip.querySelectorAll('.f2-ticks span'), cnts = strip.querySelector('.f2-cnts')
    names.innerHTML = M.map((m, i) => `<div class="f2-who" data-i="${i}"><span class="f2-line"><span class="f2-gl"></span><span class="f2-name">${m.name}</span><span class="f2-model">${m.model}</span></span><span class="f2-prog"></span></div>`).join('')
    const cur = run.add('<div class="f2-cur" style="display:none"><b></b></div>', axis)
    cur.style.height = M.length * LANE + 'px'
    const setMain = (h) => { W.main.style.bottom = (6 + h + 6) + 'px'; strip.style.height = h + 'px'; paint() }
    setMain(FOLD_H)
    strip.style.opacity = 0

    // render the strip as of `tv`, the axis spanning [0, max(ta, 2)] (lane-layout.ts: at least 2 minutes, now at the right)
    const ago = (m) => m < .5 ? 'now' : `${Math.max(1, Math.round(m))}m ago`
    const render = (ta, tv) => {
      const span = Math.max(ta, 2), X = (m) => Math.max(0, Math.min(1, m / span)) * AW, ly = (i) => i * LANE + LINE
      let s = M.map((_, i) => `<line x1="0" x2="${AW}" y1="${ly(i)}" y2="${ly(i)}" stroke="var(--b2)"/>`).join('')
      s += `<line x1="${AW}" x2="${AW}" y1="0" y2="${M.length * LANE}" stroke="var(--t3)" stroke-dasharray="2 2"/>`
      M.forEach((m, i) => m.spans.forEach(([a, b, k]) => {
        if (a > tv) return
        const e = Math.min(b === null ? tv : b, tv)
        s += `<rect x="${X(a)}" y="${ly(i) - 2}" width="${Math.max(2, X(e) - X(a))}" height="4" rx="2" fill="${k === 'asking' ? 'var(--attention)' : 'var(--working)'}"/>`
      }))
      const seen = MSG.filter(([at]) => at <= tv), labels = []
      seen.forEach(([at, a, b, text], j) => {
        const latest = j === seen.length - 1, x = X(at), y0 = ly(a), y1 = ly(b), dir = Math.sign(y1 - y0)
        const p = Math.min(1, (tv - at) / .55), tip = y0 + (y1 - dir * 4 - y0) * p
        const col = latest ? 'var(--t1)' : 'var(--t2)'
        s += `<g fill="${col}" stroke="${col}"><circle cx="${x}" cy="${y0}" r="2.5" stroke="none"/><path fill="none" stroke-width="1" d="M ${x} ${y0 + dir * 3} L ${x} ${tip}${p > .6 ? ` M ${x - 3.5} ${tip - dir * 6} L ${x} ${tip} L ${x + 3.5} ${tip - dir * 6}` : ''}"/></g>`
        const gap = b > a ? b - 1 : b
        // cut where the next arrow crosses the same gap (TeamStrip: 碰到下一支穿过同一条缝的箭头时截断)
        const next = seen.slice(j + 1).find(([, a2, b2]) => Math.min(a2, b2) <= gap && gap < Math.max(a2, b2))
        const room = (next ? X(next[0]) : AW) - x - 12
        if (p > .5) labels.push(`<span class="f2-lab" data-latest="${latest}" style="left:${x + 6}px;top:${(ly(gap) + ly(gap + 1)) / 2 - 8}px;max-width:${Math.max(0, room)}px;opacity:${Math.min(1, (p - .5) * 3)}">${text}</span>`)
        // the receiving lane lights up while the message lands
        const glow = (tv - at - .3) / 1.1
        if (glow > 0 && glow < 1) s += `<line x1="0" x2="${AW}" y1="${y1}" y2="${y1}" stroke="#fff" stroke-opacity="${(.55 * (1 - glow)).toFixed(3)}" stroke-width="1"/>`
      })
      svg.innerHTML = s
      axis.querySelectorAll('.f2-lab').forEach(e => e.remove())
      axis.insertAdjacentHTML('beforeend', labels.join(''))
      M.forEach((m, i) => {
        const st = stateAt(m, tv), who = names.children[i]
        who.querySelector('.f2-gl').innerHTML = wv.glyph(G[st])
        const pr = who.querySelector('.f2-prog')
        pr.textContent = st === 'idle' ? 'Idle' : actAt(m, tv); pr.dataset.att = st === 'asking'
        const lit = MSG.some(([at, , b]) => b === i && tv - at > .3 && tv - at < 1.4)
        who.querySelector('.f2-name').style.color = lit ? '#fff' : ''
      })
      const c = counts(tv)
      cnts.innerHTML = [['working', 'running'], ['asking', 'needs_you'], ['idle', 'idle']].filter(([k]) => c[k]).map(([k, g]) => `<span class="f2-cnt">${wv.glyph(g)}${c[k]}</span>`).join('')
      ticks[0].textContent = ago(span); ticks[1].textContent = ago(span / 2)
    }

    // ---- entrance: the lead's turn prints, the strip appears and opens ----
    setLead('running'); setFold(0); paint()
    run.fx(W.el, [{ opacity: 0, transform: 'translateY(14px)' }, { opacity: 1, transform: 'none' }], { duration: 600 })
    await run.wait(500)
    for (shown = 1; shown <= 3; shown++) { paint(); await run.wait(220) }
    for (; shown <= T.length; shown++) { paint(); await run.wait(shown === 9 ? 360 : 140) }
    render(0, 0)
    run.fx(strip, [{ opacity: 0, transform: 'translateY(10px)' }, { opacity: 1, transform: 'none' }], { duration: 420 }); strip.style.opacity = 1
    await run.wait(500)
    await f2Tween(run, FOLD_H, OPEN_H, 650, setMain)

    // ---- time runs; the visitor can scrub along the lanes ----
    let ta = 0, scrub = null, touched = false
    const showCur = (tv) => {
      if (tv === null) { cur.style.display = 'none'; render(ta, ta); return }
      const span = Math.max(ta, 2), x = Math.min(1, tv / span) * AW
      cur.style.display = ''; cur.style.left = x + 'px'
      const ago_ = ta - tv; cur.firstElementChild.textContent = ago_ < .5 ? 'now' : `${Math.round(ago_)}m ago`
      render(ta, tv)
    }
    run.on(axis, 'pointermove', (e) => {
      touched = true
      const r = axis.getBoundingClientRect(), f = Math.max(0, Math.min(1, (e.clientX - r.left) / r.width))
      scrub = f * Math.max(ta, 2); showCur(Math.min(scrub, ta))
    })
    run.on(axis, 'pointerleave', () => { scrub = null; showCur(null) })
    const clock = async (to, perMin) => {
      let last = performance.now()
      while (ta < to) {
        await run.wait(30)
        const now = performance.now()
        if (scrub === null) { ta = Math.min(to, ta + (now - last) / perMin); render(ta, ta); setFold(ta) }
        last = now
      }
    }
    await clock(10.75, 880)

    // ---- the ghost replays a moment when the visitor has not ----
    if (!touched) {
      const a = run.at(axis), y = a.t + LANE * 1.5
      await f2Ghost(run, { x: a.l + AW * .92, y }, 650)
      const done = await f2Tween(run, .92, .3, 1500, (f) => {
        if (touched) return
        scrub = f * Math.max(ta, 2); showCur(scrub)
        run.ghostEl.style.transform = `translate(${a.l + AW * f}px,${y}px)`; run.ghostAt = { x: a.l + AW * f, y }
      }, () => touched)
      if (done) await f2Tween(run, .3, .62, 900, (f) => {
        if (touched) return
        scrub = f * Math.max(ta, 2); showCur(scrub)
        run.ghostEl.style.transform = `translate(${a.l + AW * f}px,${y}px)`; run.ghostAt = { x: a.l + AW * f, y }
      }, () => touched)
      await run.wait(500)
      if (!touched) { scrub = null; showCur(null) }
      await f2Hide(run)
    }
    while (scrub !== null) await run.wait(100)

    // ---- docs needs you: the lane, the strip and the lead's row turn pink, the lead's TUI asks ----
    await clock(END, 880)
    setLead('needs_you'); bottom = ASK; paint()
    run.fx(term, [{ filter: 'brightness(1.25)' }, { filter: 'none' }], { duration: 600 })
    await run.wait(1500)
    while (scrub !== null) await run.wait(100)

    // ---- fold the strip: one line with the one that needs you and Go to it ----
    const tog = strip.querySelector('.f2-tog'), go = strip.querySelector('.f2-go'), folded = strip.querySelector('.f2-fold')
    await run.act(tog, { ms: 1400 })
    strip.dataset.open = 'false'; tog.setAttribute('aria-label', 'Expand team')
    strip.querySelector('.f2-ask').textContent = 'docs Confirm: Editing docs/pay.md'
    folded.style.display = 'inline-flex'
    await f2Tween(run, OPEN_H, FOLD_H, 520, setMain)
    await run.wait(500)
    await run.act(go, { ms: 1500 })
    // the keyboard is in the lead's terminal: 1 · Yes
    run.fx(W.main, [{ boxShadow: 'var(--card-edge),0 0 0 2px #8fb6ff' }, { boxShadow: 'var(--card-edge),0 0 0 2px #8fb6ff00' }], { duration: 900 })
    await run.wait(500)
    T.push('', '<span class="f2g">⏺</span> <span class="d">docs ·</span> <span class="w">Update</span>(docs/pay.md)', '<span class="d">  ⎿  Updated docs/pay.md with 24 additions</span>')
    shown = T.length; bottom = INPUT
    M[4].spans[1][1] = END + .1; M[4].spans.push([END + .1, null, 'working']); M[4].acts.push([END + .1, 'Editing docs/pay.md'])
    ta = END + .2; render(ta, ta); setFold(ta); setLead('running'); paint()
    folded.style.display = 'none'
    await run.wait(1400)
    strip.dataset.open = 'true'; tog.setAttribute('aria-label', 'Collapse team')
    await f2Tween(run, FOLD_H, OPEN_H, 600, setMain)
    await clock(END + 1.6, 880)
    await run.wait(2600)
  },
}

/* ================= PF3 · terminal or chat ================= */
EXP.PF3 = {
  big: true,
  dur: 24,
  label: 'PF3 一条分界线',
  note: '<b>本质：</b>同一个会话的两种画法：Claude Code 自己的终端，或者 Wavi 的对话。<b>出场：</b>会话先整屏是 Claude Code 的终端，一行行打出；一条白银分界线从右边滑进来，线右边同一段内容是对话：你的话成了气泡，回答是正文，工具调用在线上收成一行摘要，确认提示变成带 Deny / Allow 的卡片，每一行左右对齐。<b>交互：</b>拖分界线；不动的话光标来回扫。',
  async play(cv, run) {
    const W = wv.window(cv, { x: 0, y: 0, w: 1280, h: 768 })
    wv.sidebar(W.side, {
      projects: [
        { name: 'acme-web', colour: 1, sessions: [
          { title: 'Cookie session migration', branch: 'jacob/session-cookie', status: 'needs_you', agent: 'claude', time: '4m', selected: true },
          { title: 'Auth tests', branch: 'jacob/auth-tests', status: 'running', agent: 'codex', time: '6m' },
          { title: 'Checkout performance', branch: 'jacob/checkout-perf', status: 'running', agent: 'cursor', time: '12m' },
          { title: 'Git graph layout', branch: 'jacob/graph-layout', status: 'error', agent: 'kimi', time: '3m' },
        ] },
        { name: 'wavi-site', colour: 2, sessions: [
          { title: 'Fix mobile nav jitter', branch: 'jacob/mobile-nav', status: 'done', agent: 'copilot', time: '2m' },
          { title: 'Pricing page copy', branch: 'jacob/pricing', status: 'idle', agent: 'opencode', time: '1h' },
        ] },
      ],
    })
    wv.header(W.main, { title: 'Cookie session migration', branch: 'jacob/session-cookie', git: 'Commit', gitCount: '3' })
    const MW = 1280 - 264 - 6, CH = 768 - 12 - 36
    const termL = run.add('<div class="f2-layer"></div>', W.main)
    const chatL = run.add('<div class="f2-layer"></div>', W.main)
    const col = run.add('<div class="f2-col"></div>', chatL)

    // the rows: [terminal line y, html]; the chat items sit on the same rows
    const ok = '<span class="f2g">⏺</span>'
    const TL = [
      [24, '<span class="s">&gt; migrate sessions to signed cookies</span>'],
      [64, '⏺ I’ll move the session store to signed cookies and add a migration.'],
      [104, `${ok} <span class="w">Read</span>(src/auth/session.ts)`], [124, '<span class="d">  ⎿  Read 88 lines</span>'],
      [144, `${ok} <span class="w">Update</span>(src/auth/session.ts)`], [164, '<span class="d">  ⎿  Updated src/auth/session.ts with <span class="f2g">42 additions</span> and <span class="r">17 removals</span></span>'],
      [184, `${ok} <span class="w">Bash</span>(pnpm prisma migrate dev)`], [204, '<span class="d">  ⎿  Migration applied</span>'],
      [224, `${ok} <span class="w">Bash</span>(pnpm test auth)`], [244, '<span class="d">  ⎿  14 passed</span>'],
      [284, '⏺ Done. Sessions use signed cookies, and the 14 auth tests pass.'],
      [324, '<span class="s">&gt; add a rollback script too</span>'],
      [364, '⏺ Adding scripts/rollback.ts so the old table can come back.'],
      [404, `${ok} <span class="w">Write</span>(scripts/rollback.ts)`], [424, '<span class="d">  ⎿  Wrote 36 lines to scripts/rollback.ts</span>'],
      [444, `${ok} <span class="w">Bash</span>(pnpm test rollback)`], [464, '<span class="d">  ⎿  3 passed</span>'],
    ]
    const tl = TL.map(([y, html]) => run.add(`<div class="f2-tl" style="top:${y}px">${html}</div>`, termL))
    const C = (y, html) => { const el = wv.node(html); el.style.top = y + 'px'; col.appendChild(el); return el }
    C(15, `<div class="wv-user"><div class="wv-bub">migrate sessions to signed cookies</div></div>`)
    C(63, `<p class="wv-txt">I’ll move the session store to signed cookies and add a migration.</p>`)
    const S1 = 174, S2 = 434
    C(S1, `<div class="f2-sumrow"><span class="f2-st">Read 1 file, Edited 1 file, Ran 2 commands</span>${wv.icon('ChevronRight', 16)}<span class="a">+42</span><span class="x">−17</span></div>`)
    C(283, `<p class="wv-txt">Done. Sessions use signed cookies, and the 14 auth tests pass.</p>`)
    C(315, `<div class="wv-user"><div class="wv-bub">add a rollback script too</div></div>`)
    C(363, `<p class="wv-txt">Adding <code>scripts/rollback.ts</code> so the old table can come back.</p>`)
    C(S2, `<div class="f2-sumrow"><span class="f2-st">Wrote 1 file, Ran 1 command</span>${wv.icon('ChevronRight', 16)}<span class="a">+36</span></div>`)
    // the dock: the permission card (Cards.tsx PermissionCard) above the composer
    const cmp = wv.composer(chatL, {})
    cmp.el.style.zIndex = 1
    cmp.el.insertAdjacentHTML('afterbegin', `<section class="f2-card"><header>${wv.glyph('needs_you')}<h4>Claude Code wants to run a command</h4></header><pre>pnpm prisma migrate deploy</pre><div class="f2-acts"><span class="f2-b">Deny<i>⎋</i></span><span class="f2-b">Always allow</span><span class="f2-b" data-primary>Allow<i>↵</i></span></div></section>`)
    const card = cmp.el.querySelector('.f2-card')
    // the TUI's permission prompt, its first line on the card's title row
    await new Promise(requestAnimationFrame)
    const cardTop = card.getBoundingClientRect().top - chatL.getBoundingClientRect().top
    const k = chatL.getBoundingClientRect().height / chatL.offsetHeight
    const py = Math.round(cardTop / k) + 12
    const RULE = '<span class="f2-rule">' + '─'.repeat(124) + '</span>'
    const ask = [
      [py - 20, RULE], [py, ' <span class="w">Bash command</span>'], [py + 20, '   pnpm prisma migrate deploy'], [py + 40, '<span class="d">   Apply pending migrations to the production database</span>'],
      [py + 70, ' Do you want to proceed?'], [py + 90, ' <span class="p">❯ 1. Yes</span>'], [py + 110, '   2. Yes, and don’t ask again for <span class="w">pnpm prisma</span> commands in this project'], [py + 130, '   3. No, and tell Claude what to do differently <span class="d">(esc)</span>'],
    ].map(([y, html]) => run.add(`<div class="f2-tl" style="top:${y}px">${html}</div>`, termL))

    // the seam
    const fan = run.add(`<svg class="f2-fan" width="${MW}" height="${CH}"></svg>`, W.main)
    const G1 = [104, 144, 184, 224], G2 = [404, 444]
    const fanY = [...G1.map(y => [y + 10, S1 + 10]), ...G2.map(y => [y + 10, S2 + 10])]
    const fans = fanY.map(() => { fan.insertAdjacentHTML('beforeend', '<path fill="none" stroke="#ffffff55" stroke-width="1"/>'); return fan.lastElementChild })
    const hd = run.add(`<div class="f2-hd" style="left:${MW}px"><div class="f2-ln"></div><div class="f2-hit"></div><div class="f2-knob" style="top:${CH / 2 - 29}px"><i></i><i></i><i></i></div></div>`, W.main)
    const tagL = run.add('<span class="f2-tag">Terminal</span>', W.main), tagR = run.add('<span class="f2-tag">Chat</span>', W.main)
    tagL.style.top = tagR.style.top = (36 + 8) + 'px'
    let hx = MW
    const setHx = (x) => {
      hx = x
      termL.style.clipPath = `inset(0 ${MW - x}px 0 0)`
      chatL.style.clipPath = `inset(0 0 0 ${x}px)`
      hd.style.left = x + 'px'
      const L = Math.max(145, x + 44), Wd = Math.min(720, MW - 24 - L)
      col.style.left = L + 'px'; col.style.width = Wd + 'px'
      cmp.el.style.left = L + 'px'; cmp.el.style.width = Math.max(Wd, 300) + 'px'; cmp.el.style.marginLeft = 0
      tagL.style.left = (x - 14 - tagL.offsetWidth) + 'px'; tagR.style.left = (x + 14) + 'px'
      tagL.style.opacity = x > 110 ? 1 : 0; tagR.style.opacity = x < MW - 70 ? 1 : 0
      const on = x > 150 && x < MW - 60
      fan.style.opacity = on ? 1 : 0
      fanY.forEach(([y, s], i) => fans[i].setAttribute('d', `M${x - 40} ${y} C ${x - 8} ${y}, ${L - 30} ${s}, ${L - 8} ${s}`))
    }
    setHx(MW)

    // entrance: the TUI writes itself, then the seam slides in
    run.fx(W.el, [{ opacity: 0, transform: 'translateY(14px)' }, { opacity: 1, transform: 'none' }], { duration: 600 })
    ;[...tl, ...ask].forEach((el, i) => run.fx(el, [{ opacity: 0, transform: 'translateY(4px)' }, { opacity: 1, transform: 'none' }], { duration: 240, delay: 350 + i * 75, fill: 'backwards' }))
    await run.wait(350 + (tl.length + ask.length) * 75 + 500)
    await f2Tween(run, MW, MW * .56, 1100, setHx)

    // drag
    let userMode = false, drag = null, last = 0
    const grab = (e) => { e.preventDefault(); userMode = true; last = performance.now(); drag = true }
    run.on(hd.querySelector('.f2-hit'), 'pointerdown', grab)
    run.on(hd.querySelector('.f2-knob'), 'pointerdown', grab)
    run.on(window, 'pointermove', (e) => {
      if (!drag) return
      last = performance.now()
      const p = f2Pt(cv, e), m = run.at(W.main)
      setHx(Math.max(24, Math.min(MW - 24, p.x - m.l)))
    })
    run.on(window, 'pointerup', () => { drag = null; last = performance.now() })

    // the ghost sweeps the seam
    const knobAt = () => { const m = run.at(W.main); return { x: m.l + hx, y: m.t + 36 + CH / 2 } }
    await run.wait(700)
    let first = true
    for (const f of [.24, .62, .38, .52]) {
      if (userMode) break
      if (first) { await f2Ghost(run, knobAt(), 600); first = false }
      const done = await f2Tween(run, hx, MW * f, 1500, (x) => { setHx(x); const k1 = knobAt(); run.ghostEl.style.transform = `translate(${k1.x}px,${k1.y}px)`; run.ghostAt = k1 }, () => userMode)
      if (!done) break
      await run.wait(700)
    }
    await f2Hide(run)
    if (userMode) while (performance.now() - last < 5000 || drag) await run.wait(250)
    await run.wait(1800)
  },
}
