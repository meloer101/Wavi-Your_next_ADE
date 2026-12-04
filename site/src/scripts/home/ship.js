import { STOP, SPRING, EXP, h, ic, GHOST, windowShell, sessionRow } from './core.js'

/* The ship section: E3 (a bead walks the rail Changes, Commit, Push, Create PR, Merge, and the branch graph above it follows;
   from x-more-c) and E2 (a GitHub issue is claimed, worked and merged; from x-ship). Drawn with the page's own .win / .row / .card
   pieces (site.css "drawn app pieces"), not the faithful shell. */
async function relabel(run, btn, text) {
  const old = btn.querySelector('.lb')
  const nw = h(`<span class="lb" style="position:static;display:inline-block">${text}</span>`)
  await run.anim(old, [{ transform: 'none', opacity: 1 }, { transform: 'translateY(-10px)', opacity: 0 }], { duration: 180 })
  old.replaceWith(nw)
  await run.anim(nw, [{ transform: 'translateY(10px)', opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: 220, easing: SPRING })
}

;(() => {
  if (document.getElementById('x-more-c')) return
  const silver = 'background:linear-gradient(180deg,#ffffff 0%,#f2f4f8 12%,#d3d7df 40%,#8e94a1 50%,#c4c8d1 57%,#eceef2 80%,#ffffff 91%,#b2b7c1 100%);border:1px solid #ffffffd9;box-shadow:inset 0 1px 0 #fff,inset 0 -6px 10px -6px #5d6472aa,0 2px 0 #6f7480,0 3px 0 #3b3e46,0 10px 26px -6px #000c,0 0 22px -8px #dfe6ff66'
  document.head.insertAdjacentHTML('beforeend', `<style id="x-more-c">
.xc-bead{width:76px;height:40px;border-radius:20px;display:flex;gap:5px;align-items:center;justify-content:center;cursor:grab;touch-action:none;z-index:20;${silver}}
.xc-bead i,.xc-knob i{position:static;width:2px;height:14px;border-radius:1px;background:#5d6472;box-shadow:1px 0 0 #fff}
.xc-bead.lock{cursor:default;box-shadow:inset 0 1px 0 #fff,inset 0 -6px 10px -6px #5d6472aa,0 2px 0 #6f7480,0 3px 0 #3b3e46,0 10px 26px -6px #000c,0 0 28px -4px #3dd68c88}
.xc-track{height:2px;border-radius:1px;background:#ffffff1f}
.xc-fill{height:4px;border-radius:2px;background:linear-gradient(180deg,#ffffff,#a9aeb9 55%,#eceef2);box-shadow:0 0 10px #dfe6ff55}
.xc-st{width:14px;height:14px;border-radius:50%;border:1.5px solid #ffffff40;background:#070708;transition:background .3s,border-color .3s}
.xc-st.on{background:#ededed;border-color:#ededed}
.xc-sl{font-size:13px;color:var(--ink2);white-space:nowrap;transform:translateX(-50%);transition:color .3s}
.xc-sl.on{color:#ededed}
.xc-del{color:#ff5c5c}
.xc-hd{width:0;z-index:12}
.xc-hd>*{position:absolute}
.xc-hd .xc-line{left:-1px;top:0;bottom:0;width:2px;background:linear-gradient(#fff0,#ffffffd0 12%,#ffffffd0 88%,#fff0);box-shadow:0 0 14px #dfe6ff99}
.xc-hd .xc-hit{left:-14px;top:0;bottom:0;width:28px;cursor:ew-resize;touch-action:none}
.xc-knob{left:-19px;width:38px;height:58px;border-radius:19px;display:flex;gap:5px;align-items:center;justify-content:center;cursor:ew-resize;touch-action:none;${silver}}
.xc-tag{font:500 11px var(--mono);letter-spacing:.04em;color:var(--ink2);white-space:nowrap;padding:2px 8px;border-radius:99px;background:#15151a;border:1px solid #ffffff14}
.xc-sum{display:flex;gap:8px;align-items:center;font-size:13px;color:var(--ink2);white-space:nowrap}
.xc-sum svg{position:static}
</style>`)
})()

const xcSide = (side) => {
  side.insertAdjacentHTML('beforeend',
    `<div class="proj" style="top:96px">${ic('folder', 14, 'style="position:static;color:#9b8afb"')}acme-web</div>` +
    sessionRow({ t: 'Cookie session migration', b: 'jacob/session-cookie', agent: 'claude', st: 'done', sel: true, top: 120 }) +
    sessionRow({ t: 'Auth tests', b: 'jacob/auth-tests', agent: 'codex', st: 'running', top: 180 }) +
    sessionRow({ t: 'Checkout performance', b: 'jacob/checkout-perf', agent: 'cursor', st: 'need', word: 'Allow pnpm bench?', top: 240 }) +
    sessionRow({ t: 'Git graph layout', b: 'jacob/graph-layout', agent: 'kimi', st: 'err', top: 300 }) +
    `<div class="proj" style="top:376px">${ic('folder', 14, 'style="position:static;color:#9b8afb"')}wavi-site</div>` +
    sessionRow({ t: 'Fix mobile nav jitter', b: 'jacob/mobile-nav', agent: 'copilot', st: 'done', top: 400 }) +
    sessionRow({ t: 'Pricing page copy', b: 'jacob/pricing', agent: 'opencode', st: 'idle', top: 460 }))
}
/** rAF tween on a number; resolves early when `stop()` turns true */
const xcTween = (run, from, to, dur, f, stop = () => false) => new Promise((res, rej) => {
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
const xcK = (cv) => cv.getBoundingClientRect().width / cv.offsetWidth

EXP.E3 = {
  big: true,
  label: 'E3 珠子走轨道',
  note: '<b>本质：</b>一条只能往前走的流水线，中间只有一站能退：改动从分支走到 main，「创建 PR」之后还能撤回到「推送」。<b>出场：</b>图谱先画出来，轨道下方一颗白银珠子落在起点；珠子每到一站，上面的图谱就发生那一步：提交点落定、提交飞上 origin、PR 卡片滑出、分支弯回 main；会话头的按钮永远写着下一站。往回拖过「推送」会被弹回，只有 PR 那一站能拖回去，卡片原路收回。<b>交互：</b>你可以自己拖珠子，或点会话头的按钮和 Undo；不动的话光标代你拖。',
  async play(cv, run) {
    const { side, main } = windowShell(run)
    xcSide(side)
    main.insertAdjacentHTML('beforeend', `<div class="hdr"></div><div class="ttl">Cookie session migration <small>${ic('branch', 12, 'style="position:static;vertical-align:-1px"')} jacob/session-cookie</small></div>`)
    const btn = run.add(`<button class="gbtn" style="right:14px;top:9px"><span class="lb" style="position:static;display:inline-block">Commit</span>${ic('down', 9, 'style="position:static"')}</button>`, main)
    const undo = run.add(`<button class="gbtn" style="right:168px;top:9px;opacity:0;pointer-events:none">${ic('undo', 12, 'style="position:static"')}Undo</button>`, main)
    // git graph, canvas coordinates
    const svg = run.svg()
    const P = (d, a) => run.path(svg, d, a)
    const mainLine = P('M300 440 L1180 440', 'stroke="#6b6b6b" stroke-width="2"')
    const branch = P('M360 440 C 410 440, 390 320, 460 320 L 660 320', 'stroke="#5ea1ff" stroke-width="2"')
    const origin = P('M440 190 L 700 190', 'stroke="#ffffff30" stroke-width="2" stroke-dasharray="4 6"')
    run.fx(mainLine, [{ opacity: 0 }, { opacity: 1 }], { duration: 400 })
    run.draw(branch, 700).then(() => { branch.style.strokeDasharray = '' }).catch(() => {})
    run.add(`<span class="lbl" style="left:300px;top:452px">main</span>`)
    run.add(`<span class="lbl" style="left:460px;top:332px;color:#5ea1ff">jacob/session-cookie</span>`)
    run.add(`<span class="lbl" style="left:440px;top:162px">origin/jacob/session-cookie</span>`)
    ;[500, 580].forEach(x => run.add(`<div style="left:${x - 6}px;top:314px;width:12px;height:12px;border-radius:50%;background:#5ea1ff"></div>`))
    const wip = run.add(`<div style="left:654px;top:314px;width:12px;height:12px;border-radius:50%;border:1.5px dashed #ededed"></div>`)
    const wipL = run.add(`<span class="lbl" style="left:680px;top:310px;color:#ededed">3 files <span style="color:#3dd68c">+42</span> <span style="color:#ff5c5c">−17</span></span>`)
    const diff = run.add(`<div class="term" style="left:262px;top:500px;font-size:12px;line-height:19px"><span class="dim">M</span> src/auth/session.ts        <span class="ok">+30</span> <span class="xc-del">−12</span>\n<span class="dim">M</span> src/auth/cookie.ts          <span class="ok">+9</span> <span class="xc-del">−5</span>\n<span class="dim">A</span> prisma/migrations/0042.sql  <span class="ok">+3</span></div>`)
    // rail
    const X = [380, 565, 750, 935, 1120], RY = 650, NAMES = ['Changes', 'Commit', 'Push', 'Create PR', 'Merge']
    const NEXT = ['Commit', 'Push', 'Create PR', 'Merge PR #128']
    run.add(`<div class="xc-track" style="left:${X[0]}px;top:${RY - 1}px;width:${X[4] - X[0]}px"></div>`)
    const fill = run.add(`<div class="xc-fill" style="left:${X[0]}px;top:${RY - 2}px;width:0"></div>`)
    const dots = X.map((x, i) => run.add(`<div class="xc-st ${i === 0 ? 'on' : ''}" style="left:${x - 7}px;top:${RY - 7}px"></div>`))
    const labels = X.map((x, i) => run.add(`<span class="xc-sl ${i === 0 ? 'on' : ''}" style="left:${x}px;top:${RY + 26}px">${NAMES[i]}</span>`))
    const back = P(`M${X[3]} ${RY - 14} C ${X[3] - 40} ${RY - 64}, ${X[2] + 40} ${RY - 64}, ${X[2]} ${RY - 14}`, 'stroke="#8fb6ff70" stroke-width="1.2" stroke-dasharray="3 4"')
    run.add(`<span style="left:${(X[2] + X[3]) / 2 - 7}px;top:${RY - 66}px;color:#8fb6ff">${ic('undo', 14)}</span>`)
    const bead = run.add(`<div class="xc-bead" style="left:${X[0] - 38}px;top:${RY - 20}px"><i></i><i></i><i></i></div>`)
    let bx = X[0]
    const setBead = (x) => { bx = x; bead.style.left = (x - 38) + 'px'; fill.style.width = Math.max(0, x - X[0]) + 'px' }
    ;[fill, ...dots, ...labels, bead].forEach((el, i) => run.fx(el, [{ opacity: 0, transform: (el.classList.contains('xc-sl') ? 'translateX(-50%) ' : '') + 'translateY(10px)' }, { opacity: 1, transform: el.classList.contains('xc-sl') ? 'translateX(-50%)' : 'none' }], { duration: 420, delay: 300 + i * 40, fill: 'backwards' }))
    run.fx(bead, [{ transform: 'translateY(-60px)' }, { transform: 'none' }], { duration: 700, delay: 700, easing: SPRING, fill: 'backwards' })

    let pos = 0, busy = false, userMode = false, poke = null, card = null, checksDone = null
    const mark = () => { dots.forEach((d, i) => d.classList.toggle('on', i <= pos)); labels.forEach((l, i) => l.classList.toggle('on', i <= pos)) }
    const slide = (to, dur = 560, withGhost = false) => xcTween(run, bx, to, dur, (x) => { setBead(x); if (withGhost) ghostTo(x, RY) })
    const ghost = () => run.ghostEl || (run.ghostEl = run.add(GHOST))
    const ghostTo = (x, y) => { ghost().style.transform = `translate(${x}px,${y}px)`; run.ghostAt = { x, y } }
    const prCard = () => run.add(`<div class="card" style="left:910px;top:150px;width:340px;height:178px;padding:14px 16px"><span class="s" style="margin:0">${ic('pr', 14, 'style="position:static;color:#3dd68c"')}<b style="font-weight:500">#128 Migrate sessions to signed cookies</b></span><span class="p" style="margin-top:4px">jacob/session-cookie → main</span><div class="ck" style="position:static;margin-top:12px;display:grid;gap:7px"></div></div>`)
    const step = async (to) => {
      if (to === 1) {
        wip.style.border = '0'; wip.style.background = '#5ea1ff'
        run.fx(wip, [{ transform: 'scale(.3)' }, { transform: 'scale(1.6)' }, { transform: 'none' }], { duration: 420 })
        wipL.innerHTML = 'Migrate sessions to signed cookies'
        run.fx(diff, [{ opacity: 1 }, { opacity: .35 }], { duration: 400 })
      } else if (to === 2) {
        const ups = [500, 580, 660].map(x => P(`M${x} 320 C ${x} 260, ${x} 250, ${x} 190`, 'stroke="none"'))
        await Promise.all(ups.map(async (p, i) => { await run.wait(i * 110); const d = run.add('<div class="dot"></div>'); await run.travel(d, p, 620); d.style.background = '#ededed' }))
        origin.setAttribute('stroke', '#ededed'); origin.removeAttribute('stroke-dasharray'); run.fx(origin, [{ opacity: .3 }, { opacity: 1 }], { duration: 300 })
      } else if (to === 3) {
        card = prCard(); await run.anim(card, [{ opacity: 0, transform: 'translateX(40px)' }, { opacity: 1, transform: 'none' }], { duration: 480, easing: SPRING })
        undo.style.pointerEvents = 'auto'; run.fx(undo, [{ opacity: 0 }, { opacity: 1 }], { duration: 250 })
        const ck = card.querySelector('.ck'), mine = card
        ;['test', 'lint', 'build'].forEach(n => ck.insertAdjacentHTML('beforeend', `<span style="position:static;display:flex;gap:8px;align-items:center;font-size:12.5px"><span class="g running" style="position:static"></span>${n}</span>`))
        checksDone = (async () => { for (const g of ck.querySelectorAll('.g')) { await run.wait(520); if (card !== mine) return; g.className = 'g done' } })()
      } else if (to === 4) {
        await checksDone
        undo.style.pointerEvents = 'none'; run.fx(undo, [{ opacity: 1 }, { opacity: 0 }], { duration: 200 })
        const m = P('M660 320 C 750 320, 790 440, 890 440', 'stroke="#3dd68c" stroke-width="2"')
        await run.draw(m, 600)
        const d = run.add('<div class="dot" style="background:#3dd68c"></div>'); await run.travel(d, m, 600)
        run.fx(mainLine, [{ stroke: '#6b6b6b' }, { stroke: '#ededed' }], { duration: 500 })
        run.add(`<div style="left:882px;top:432px;width:16px;height:16px;border-radius:50%;background:#ededed;box-shadow:0 0 0 4px #ffffff22"></div>`)
        card.querySelector('.s b').insertAdjacentHTML('afterend', '<span class="mid" style="position:static;margin-left:auto">Merged</span>')
        bead.classList.add('lock')
      }
    }
    const label = async () => {
      if (pos >= 4) { run.fx(btn, [{ opacity: 1 }, { opacity: 0 }], { duration: 300 }); btn.style.pointerEvents = 'none'; return }
      if (btn.querySelector('.lb').textContent !== NEXT[pos]) await relabel(run, btn, NEXT[pos])
    }
    const undoPR = async () => {
      undo.style.pointerEvents = 'none'; run.fx(undo, [{ opacity: 1 }, { opacity: 0 }], { duration: 200 })
      const c = card; card = null
      run.fx(back, [{ stroke: '#8fb6ff70' }, { stroke: '#8fb6ff' }, { stroke: '#8fb6ff70' }], { duration: 700 })
      await run.anim(c, [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'translateX(40px) scale(.96)' }], { duration: 360 }); c.remove()
    }
    /** move the bead to station `to`, doing each step it passes; returns after the label settles */
    const goTo = async (to, withGhost = false) => {
      busy = true
      try {
        if (to < pos) {
          await slide(X[to], 520, withGhost)
          await undoPR(); pos = to
        } else {
          while (pos < to) { await slide(X[pos + 1], 520, withGhost); pos++; mark(); await step(pos) }
          if (bx !== X[pos]) await slide(X[pos], 220, withGhost)
        }
        mark(); await label()
      } finally { busy = false }
    }
    const bounce = async (withGhost = false) => {
      await slide(X[pos], 420, withGhost)
      run.fx(bead, [{ transform: 'translateX(0)' }, { transform: 'translateX(-6px)' }, { transform: 'translateX(5px)' }, { transform: 'translateX(-3px)' }, { transform: 'none' }], { duration: 360 })
    }
    const minIdx = () => (pos === 3 ? 2 : pos)
    // the visitor drags the bead
    let drag = null
    run.on(bead, 'pointerdown', (e) => {
      if (busy || pos >= 4) return
      e.preventDefault(); userMode = true; poke?.()
      const c = cv.getBoundingClientRect(), k = xcK(cv)
      drag = { c, k, off: bx - (e.clientX - c.left) / k }
    })
    run.on(window, 'pointermove', (e) => {
      if (!drag) return
      let x = (e.clientX - drag.c.left) / drag.k + drag.off
      const lo = X[minIdx()]
      if (x < lo) x = lo - (lo - x) * .25
      setBead(Math.min(X[4] + 12, x))
    })
    run.on(window, 'pointerup', () => {
      if (!drag) return
      drag = null
      const near = X.reduce((b, x, i) => (Math.abs(x - bx) < Math.abs(X[b] - bx) ? i : b), 0)
      if (near < minIdx()) bounce().catch(() => {})
      else goTo(near).catch(() => {})
    })
    run.on(btn, 'click', () => { if (busy || pos >= 4) return; userMode = true; poke?.(); goTo(pos + 1).catch(() => {}) })
    run.on(undo, 'click', () => { if (busy || pos !== 3) return; userMode = true; poke?.(); goTo(2).catch(() => {}) })

    await run.wait(1500)
    // the ghost drags unless the visitor takes over
    const script = [1, 2, 'try', 3, 2, 3, 4]
    for (const s of script) {
      const who = await Promise.race([new Promise(r => { poke = () => r('you') }), run.wait(800).then(() => 'ghost')]); run.check()
      if (who === 'you' || userMode) break
      const g = ghost(), from = run.ghostAt || { x: bx + 140, y: RY + 110 }
      await run.anim(g, [{ transform: `translate(${from.x}px,${from.y}px)` }, { transform: `translate(${bx}px,${RY}px)` }], { duration: 600 })
      ghostTo(bx, RY)
      if (s === 'try') {
        // pull back towards Commit: the rail does not give
        busy = true
        await xcTween(run, bx, X[1] + 40, 520, (x) => { const lo = X[pos]; setBead(lo - (lo - x) * .25); ghostTo(x, RY) })
        await bounce(true); ghostTo(bx, RY); busy = false
        continue
      }
      await goTo(s, true)
    }
    // wait for the merge, whoever drives
    const t0 = performance.now()
    while (pos < 4 && performance.now() - t0 < 45000) await run.wait(200)
    await run.wait(2600)
  }
}

EXP.E2 = {
  label: 'E2 issue 被自动领走',
  note: '<b>本质：</b>任务从 GitHub 流进来、做完再流回去：一个 issue 被 Wavi 认领，变成会话，跑完验收命令，你批准后合进 main 并关掉 issue。<b>出场：</b>左边是 issue 列表，打了标签的那条被认领后抬起来，沿弧线飞进右边 Wavi 的侧栏，变成正在跑的会话；验收逐条变绿。<b>交互：</b>点「Approve #141」（不点就由光标代点），左边那条 issue 随之划掉、关闭。',
  async play(_cv, run) {
    const gh = run.add(`<div class="layer" style="left:0;top:40px;width:340px;height:520px;border-radius:12px;background:#0d0d10;border:1px solid #ffffff1a"><div style="left:16px;top:14px;font-weight:600;font-size:14px">Issues <span class="mid" style="font-weight:400">acme/web</span></div></div>`)
    const issues = [[141, 'Upload fails over 10 MB', true], [139, 'Typo on pricing page', false], [137, 'Slow search on mobile', false]]
    const rows = issues.map(([n, t, lab], i) => run.add(`<div style="left:12px;top:${52 + i * 74}px;width:316px;height:64px;border-radius:9px;padding:10px 12px;background:#15151a;border:1px solid #ffffff10;font-size:13px"><div style="position:static;display:flex;gap:8px;align-items:center"><span class="st" style="position:static;width:12px;height:12px;border-radius:50%;border:1.6px solid #3dd68c"></span><span class="tt" style="position:static">${t}</span></div><div style="position:static;margin-top:6px;display:flex;gap:6px;align-items:center;font-size:12px;color:#808080">#${n}${lab ? '<span class="tag" style="position:static;padding:0 7px;border-radius:99px;border:1px solid #8fb6ff66;color:#8fb6ff">wavi</span>' : ''}<span class="as" style="position:static"></span></div></div>`, gh))
    const win = run.add(`<div class="layer" style="left:380px;top:0;width:620px;height:600px"></div>`)
    const W = h(`<div class="win" style="width:620px"><div class="lights"><i></i><i></i><i></i></div><div class="side" style="width:180px"></div><div class="main" style="left:180px"></div></div>`); win.appendChild(W)
    const side = W.querySelector('.side'), main = W.querySelector('.main')
    side.insertAdjacentHTML('beforeend', `<div class="proj" style="top:4px">${ic('folder', 14, 'style="position:static;color:#9b8afb"')}acme-web</div>` + sessionRow({ t: 'Checkout performance', b: 'jacob/checkout-perf', agent: 'codex', top: 28 }))
    await run.wait(1200)
    // claim
    const as = rows[0].querySelector('.as'); as.textContent = '· assigned to you by Wavi'
    run.fx(as, [{ opacity: 0 }, { opacity: 1 }], { duration: 300 })
    run.fx(rows[0], [{ boxShadow: '0 0 0 0 #8fb6ff88' }, { boxShadow: '0 0 0 10px #8fb6ff00' }], { duration: 800 })
    await run.wait(900)
    const a = run.at(rows[0]), to = { x: 380 + 6 + 87, y: 40 + 88 + 28 }
    const fly = run.add(`<div class="bub" style="left:0;top:0;display:flex;gap:8px;align-items:center;box-shadow:0 12px 40px #000c">#141 Upload fails over 10 MB</div>`)
    const svg = run.svg(); const p = run.path(svg, `M${a.x} ${a.y} C ${a.x + 160} ${a.y - 120}, ${to.x - 40} ${to.y - 140}, ${to.x} ${to.y}`, 'stroke="#8fb6ff55" stroke-width="1.2" stroke-dasharray="3 5"')
    run.draw(p, 700).catch(() => {})
    await run.travel(fly, p, 900); fly.remove()
    const r = h(sessionRow({ t: '#141 Upload fails over 10 MB', b: 'jacob/issue-141', agent: 'claude', sel: true, top: 88 })); side.appendChild(r)
    run.fx(r, [{ opacity: 0, transform: 'scale(.9)' }, { opacity: 1, transform: 'none' }], { duration: 420, easing: SPRING })
    main.insertAdjacentHTML('beforeend', `<div class="hdr"></div><div class="ttl">#141 Upload fails over 10 MB</div>`)
    const t = run.add(`<div class="term" style="left:20px;top:64px;font-size:12px;line-height:18px"></div>`, main)
    for (const l of ['⏺ Read(api/upload.ts)', '⏺ Update(api/upload.ts) <span class="ok">+18</span>', '⏺ Bash(pnpm test upload)', '  ⎿ 6 passed']) { t.insertAdjacentHTML('beforeend', l + '\n'); await run.wait(380) }
    const checks = run.add(`<div class="card" style="left:20px;top:170px;width:380px;height:120px"><span class="t">Acceptance</span><div class="ck" style="position:static;display:grid;gap:6px;margin-top:8px"></div></div>`, main)
    for (const c of ['pnpm test', 'pnpm lint', 'pnpm build']) checks.querySelector('.ck').insertAdjacentHTML('beforeend', `<span style="position:static;display:flex;gap:8px;align-items:center" class="mono"><span class="g running" style="position:static"></span>${c}</span>`)
    for (const g of checks.querySelectorAll('.g')) { await run.wait(500); g.className = 'g done' }
    r.querySelector('.g').className = 'g done'; r.querySelector('.b').textContent = 'Ready for review'
    const btn = run.add(`<button class="gbtn" style="right:14px;top:9px;background:#fff;color:#0a0a0a;border:0">Approve #141</button>`, main)
    run.fx(btn, [{ opacity: 0, transform: 'translateY(-6px)' }, { opacity: 1, transform: 'none' }], { duration: 300 })
    await run.act(btn, { ms: 1200 })
    btn.textContent = 'Merged into main'
    // the issue closes on the left
    const back = run.add(`<div class="dot" style="background:#3dd68c"></div>`)
    await run.travel(back, p, 800, true); back.remove()
    const st = rows[0].querySelector('.st'); st.style.border = '0'; st.className = 'st g done'
    rows[0].querySelector('.tt').style.textDecoration = 'line-through'; rows[0].querySelector('.tt').style.color = '#808080'
    as.textContent = '· closed by #142'
    await run.wait(800)
    await run.anim(rows[0], [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'translateX(-30px)' }], { duration: 500 })
    rows.slice(1).forEach(o => run.fx(o, [{ transform: 'none' }, { transform: 'translateY(-74px)' }], { duration: 500, easing: SPRING }))
    await run.wait(2400)
  }
}
