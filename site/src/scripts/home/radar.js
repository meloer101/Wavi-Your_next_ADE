import { SPRING, EXP } from './core.js'
import { wv } from './shell.js'

/* Formal drawing f4: PK2 (conflict radar). Every window is drawn with shell.js
   (wv), copied from the real app; labels are the app's `en` messages (conflict-radar/model.ts,
   WorktreeView.tsx, overview/github-model.ts + GitHubBoard.tsx, shared/issue-watch.ts, session-header, git-button,
   git-actions/run.ts). */
{
  const css = `
.f4-pg{position:absolute;inset:0;display:flex;flex-direction:column}
.f4-pg[hidden]{display:none}
.f4-tw{position:relative;flex:1;min-height:0;display:flex;flex-direction:column}
.f4-tw .wv-term{flex:1}
.f4-cl{color:#d97757}
.f4-rad{position:absolute;border-radius:50%;border:1px solid #ffffff12;pointer-events:none}
.f4-sweep{position:absolute;border-radius:50%;pointer-events:none}
.f4-blip{position:absolute;display:grid;place-items:center;width:34px;height:34px;border-radius:50%;background:#0d0d10;box-shadow:inset 0 0 0 1px #ffffff3d;color:#fff;transition:opacity .5s}
.f4-main{position:absolute;display:grid;place-items:center;width:40px;height:40px;border-radius:50%;background:#fff;color:#0d0d10}
.f4-lbl{position:absolute;transform:translateX(-50%);font:400 12px/16px 'JetBrains Mono Variable','JetBrains Mono',ui-monospace,monospace;color:#87888f;white-space:nowrap;transition:opacity .5s,color .5s}
.f4-chip{position:absolute;display:inline-flex;align-items:center;gap:6px;height:24px;padding:0 9px 0 7px;border-radius:12px;background:#131317;box-shadow:inset 0 1px 0 #ffffff14,inset 0 0 0 1px #ffffff1c,0 8px 20px #00000080;font:400 12px/16px 'Google Sans Variable',Inter,system-ui,sans-serif;color:#fff;white-space:nowrap;z-index:4}
.f4-chip[data-tone=conflict]{box-shadow:inset 0 0 0 1px #ff5c5c80,0 8px 20px #00000080;cursor:pointer}
.f4-chip svg{flex:none}
.f4-hit{cursor:pointer}
.f4-ghr{display:flex;align-items:center;gap:8px;height:36px;padding:0 8px;border-radius:5px;overflow:hidden}
.f4-ghr .wv-no{flex:none;font:400 12px/16px var(--mono);color:var(--t3)}
.f4-ghr .wv-gt{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f4-ghr .f4-tag{flex:none;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.f4-ghr .f4-tag[data-tone=quiet]{color:var(--t3)}.f4-ghr .f4-tag[data-tone=attention]{color:var(--attention)}
.f4-ghr .f4-ck{flex:none;width:64px;display:flex;justify-content:flex-end;align-items:center;color:var(--t2)}
.f4-ghr .f4-ck[data-state=pending]{color:var(--t3)}
.f4-ghr .f4-cm{flex:none;width:36px;display:flex;justify-content:flex-end;align-items:center;gap:4px;font:400 12px/16px var(--mono);color:var(--t3)}
.f4-ghr .f4-tm{flex:none;width:32px;text-align:right;font:400 12px/16px var(--mono);color:var(--t3)}
.f4-ghr .f4-lk{flex:none;display:flex;align-items:center;justify-content:flex-end;gap:6px;min-width:76px;max-width:45%;height:28px;margin-right:4px;padding:0 6px;border-radius:5px;font:400 13px/18px var(--ui);color:var(--t1)}
.f4-ghr .f4-lk span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.f4-ghr .f4-lk>svg{color:var(--t2)}
`
  if (!document.getElementById('f-4')) { const s = document.createElement('style'); s.id = 'f-4'; s.textContent = css; document.head.appendChild(s) }

  /** A Claude Code turn in a terminal pane: the transcript, then its input box (box-drawing, as the TUI draws it). */
  const inputBox = (cols, text = '') => {
    const bar = `<span class="d">${'─'.repeat(cols)}</span>`
    return [bar, `<span class="s">&gt;</span> ${wv.esc(text)}`, bar, `<span class="d">  ? for shortcuts</span>`]
  }
  const flash = (run, el) => run.fx(el, [{ background: '#ffffff1f' }, { background: '#ffffff00' }], { duration: 900 })

  /* ---------- PK2: the radar keeps sweeping; its findings land in the Worktree panel ---------- */
  EXP.PK2 = {
    big: true, dur: 13,
    label: 'PK2 雷达扫过',
    note: '<b>本质：</b>检查一直在后台跑：每个 worktree 和别的 worktree、和 main 都合一遍。<b>出场：</b>左边雷达扫过一个 worktree，它在右边 Worktree 面板里的那一行同时亮一下；冲突的一对连成红线并标出文件数，两行写上 Conflict；main 已前进的那行写 Behind。<b>交互：</b>点「2 files」或 Conflict 那一行，展开详情。',
    async play(cv, run) {
      const WX = 360, WW = 920, RIGHT = 366
      const w = wv.window(cv, { x: WX, y: 6, w: WW, h: 756, right: RIGHT })
      const S = [
        { id: 'cookie', title: 'Sign cookies', branch: 'jacob/cookies', agent: 'claude', status: 'running', time: '4m', ahead: '↑5' },
        { id: 'tests', title: 'Auth tests', branch: 'jacob/auth-tests', agent: 'codex', status: 'running', time: '6m', ahead: '↑3' },
        { id: 'clean', title: 'Remove localStorage reads', branch: 'jacob/cleanup', agent: 'gemini', status: 'done', time: '9m', ahead: '↑2' },
        { id: 'perf', title: 'Checkout performance', branch: 'jacob/checkout-perf', agent: 'cursor', status: 'need', time: '12m', ahead: '↑1' },
        { id: 'graph', title: 'Git graph layout', branch: 'jacob/graph-layout', agent: 'kimi', status: 'running', time: '3m', ahead: '↑4' }
      ]
      wv.sidebar(w.side, { projects: [{ name: 'acme-web', colour: 1, sessions: S.map((s, i) => ({ ...s, branch: s.status === 'need' ? 'Allow pnpm bench?' : s.branch, selected: i === 0 })) }] })
      wv.header(w.main, { title: 'Sign cookies', branch: 'jacob/cookies', git: null, tools: false })
      const tw = wv.put(w.main, '<div class="f4-tw"></div>')
      const COLS = 29
      const lines = [
        '<span class="g">⏺</span> Read(src/auth/session.ts)', '<span class="d">  ⎿  Read 64 lines</span>',
        '<span class="g">⏺</span> Update(src/auth/session.ts)', '<span class="d">  ⎿  12 additions</span>'
      ]
      const more = ['<span class="g">⏺</span> Bash(pnpm test auth)', '<span class="d">  ⎿  14 passed</span>', '<span class="g">⏺</span> Update(src/auth/cookie.ts)', '<span class="d">  ⎿  6 additions</span>']
      const term = wv.terminal(tw, { lines: [] })
      const paint = (extra = [], input = '') => { term.innerHTML = [...lines, ...extra, '', '<span class="f4-cl">✻</span> <span class="s">Writing the migration…</span>', '', ...inputBox(COLS, input)].join('\n') }
      paint()
      wv.header(w.right, { title: '', branch: '', git: 'Commit', panel: 'worktree' })
      const rowData = S.map((s) => ({ title: s.title, agent: s.agent, branch: s.branch, status: s.status, ahead: s.ahead }))
      const wt = wv.worktrees(w.right, { project: 'acme-web', rows: [{ main: true, name: 'main' }, ...rowData] })
      const rowEl = {}; S.forEach((s, i) => { rowEl[s.id] = wt.rows[i + 1] })

      // the radar
      const cx = 180, cy = 384, R = 160
      ;[R / 3, R * 2 / 3, R].forEach((r) => run.add(`<div class="f4-rad" style="left:${cx - r}px;top:${cy - r}px;width:${2 * r}px;height:${2 * r}px"></div>`))
      run.add(`<div style="left:${cx - R}px;top:${cy}px;width:${2 * R}px;height:1px;background:#ffffff0c"></div>`)
      run.add(`<div style="left:${cx}px;top:${cy - R}px;width:1px;height:${2 * R}px;background:#ffffff0c"></div>`)
      const sweep = run.add(`<div class="f4-sweep" style="left:${cx - R}px;top:${cy - R}px;width:${2 * R}px;height:${2 * R}px;background:conic-gradient(from 0deg,#ffffff00 0deg,#ffffff00 290deg,#dfe6ff0e 335deg,#dfe6ff30 359deg,#ffffff00 360deg)"><div style="position:absolute;left:${R - .75}px;top:0;width:1.5px;height:${R}px;background:linear-gradient(#ffffff00,#ffffffb0)"></div></div>`)
      const svg = run.svg()
      run.add(`<div class="f4-main" style="left:${cx - 20}px;top:${cy - 20}px">${wv.icon('GitBranch', 16)}</div>`)
      run.add(`<span class="f4-lbl" style="left:${cx}px;top:${cy + 24}px;color:#fff">main</span>`)
      const B = [
        { id: 'cookie', a: 25, r: 128, res: 'c' },
        { id: 'tests', a: 115, r: 110, res: 'c' },
        { id: 'clean', a: 205, r: 72, res: 'ok' },
        { id: 'perf', a: 250, r: 118, res: 'behind' },
        { id: 'graph', a: 312, r: 118, res: 'ok' }
      ]
      const pos = (a, r) => ({ x: cx + r * Math.sin(a * Math.PI / 180), y: cy - r * Math.cos(a * Math.PI / 180) })
      for (const b of B) {
        const s = S.find((x) => x.id === b.id); b.s = s; b.p = pos(b.a, b.r)
        b.el = run.add(`<div class="f4-blip" style="left:${b.p.x - 17}px;top:${b.p.y - 17}px;opacity:.25">${wv.mark(s.agent, 14)}</div>`)
        b.lb = run.add(`<span class="f4-lbl" style="left:${b.p.x}px;top:${b.p.y + 20}px;opacity:.25">${s.branch.replace('jacob/', '')}</span>`)
      }

      // the Worktree rows the sweep marks
      const tag = (id, tone) => { const slot = rowEl[id].querySelector('.wv-wrad'); slot.innerHTML = wv.radarTag(tone); run.fx(slot.firstElementChild, [{ opacity: 0, transform: 'translateX(6px)' }, { opacity: 1, transform: 'none' }], { duration: 380 }) }
      const DETAIL = {
        cookie: { lines: [['Conflicts with jacob/auth-tests', 'src/auth/session.ts, src/auth/cookie.ts']], actions: ['Merge into main…', 'Open folder'] },
        tests: { lines: [['Conflicts with jacob/cookies', 'src/auth/session.ts, src/auth/cookie.ts']], actions: ['Merge into main…', 'Open folder'] },
        perf: { lines: [['main moved on, 4 commits behind']], actions: ['Merge into main…', 'Open folder', 'Let agent rebase'] }
      }
      const tags = {}
      let openId = null
      const setOpen = (id) => {
        for (const k of Object.keys(rowEl)) {
          const want = k === id
          const was = rowEl[k].hasAttribute('data-open')
          if (want === was) continue
          const d = rowData[S.findIndex((s) => s.id === k)]
          const el = wv.node(wv.wtRow({ ...d, tag: tags[k], open: want ? DETAIL[k] : null }))
          rowEl[k].replaceWith(el); rowEl[k] = el; bindRow(k)
          if (want) run.fx(el.querySelector('.wv-wdet'), [{ opacity: 0, transform: 'translateY(-6px)' }, { opacity: 1, transform: 'none' }], { duration: 320 })
        }
        openId = id
      }
      const bindRow = (k) => { if (!tags[k]) return; rowEl[k].classList.add('f4-hit'); run.on(rowEl[k], 'pointerdown', () => setOpen(openId === k ? null : k)) }

      let chip = null
      const pair = (a, b) => {
        const bad = a.res === 'c' && b.res === 'c'
        const p = run.path(svg, `M${a.p.x} ${a.p.y} L ${b.p.x} ${b.p.y}`, bad ? 'stroke="#ff5c5c" stroke-width="1.6"' : 'stroke="#ffffff20" stroke-width="1"')
        run.draw(p, 500).catch(() => {})
        if (!bad) return
        const m = { x: (a.p.x + b.p.x) / 2, y: (a.p.y + b.p.y) / 2 }
        chip = run.add(`<div class="f4-chip" data-tone="conflict" style="left:${m.x + 8}px;top:${m.y - 12}px">${wv.icon('Octagon', 14).replace('<svg', '<svg style="color:#ff5c5c"')}2 files</div>`)
        run.fx(chip, [{ opacity: 0, transform: 'scale(.5)' }, { opacity: 1, transform: 'none' }], { duration: 420, easing: SPRING })
        run.on(chip, 'pointerdown', () => setOpen(openId === 'cookie' ? null : 'cookie'))
        for (const k of ['cookie', 'tests']) { tags[k] = 'conflict'; tag(k, 'conflict'); bindRow(k) }
      }
      const base = (b) => {
        const behind = b.res === 'behind'
        const p = run.path(svg, `M${cx} ${cy} L ${b.p.x} ${b.p.y}`, `stroke="#ffffff${behind ? '40' : '14'}" stroke-width="1" stroke-dasharray="3 4"`)
        run.draw(p, 400).then(() => { p.style.strokeDasharray = '3 4' }).catch(() => {})
        if (!behind) return
        const m = { x: (cx + b.p.x) / 2, y: (cy + b.p.y) / 2 }
        const c = run.add(`<div class="f4-chip" style="left:${m.x - 66}px;top:${m.y - 34}px;color:#bcbdc6">${wv.icon('ArrowDown', 14)}Behind 4</div>`)
        run.fx(c, [{ opacity: 0, transform: 'scale(.5)' }, { opacity: 1, transform: 'none' }], { duration: 420, easing: SPRING })
        tags[b.id] = 'behind'; tag(b.id, 'behind'); bindRow(b.id)
      }

      const P = 3600, t0 = performance.now(), seen = []
      let last = 0
      run.every(16, () => {
        const el = performance.now() - t0, a = (el / P * 360) % 360, rev = Math.floor(el / P)
        sweep.style.transform = `rotate(${a}deg)`
        for (const b of B) {
          const crossed = last <= a ? (b.a > last && b.a <= a) : (b.a > last || b.a <= a)
          if (!crossed) continue
          run.fx(b.el, [{ boxShadow: 'inset 0 0 0 1px #fff, 0 0 0 0 #dfe6ffcc' }, { boxShadow: 'inset 0 0 0 1px #ffffff3d, 0 0 0 16px #dfe6ff00' }], { duration: 800 })
          flash(run, rowEl[b.id])
          if (rev === 0 && !seen.includes(b)) {
            b.el.style.opacity = 1; b.lb.style.opacity = 1; b.lb.style.color = '#bcbdc6'
            seen.forEach((o) => pair(o, b)); base(b); seen.push(b)
          }
        }
        last = a
      })
      // the agent keeps working in its terminal meanwhile
      for (let i = 0; i < more.length; i += 2) { await run.wait(900); paint(more.slice(0, i + 2)) }
      await run.wait(P + 400 - 1800)
      const who = await run.act(chip, { ms: 1100 })
      if (who === 'ghost' && openId !== 'cookie') setOpen('cookie')
      await run.wait(3600)
      if (who === 'ghost') setOpen('perf')
      await run.wait(3400)
    }
  }
}
