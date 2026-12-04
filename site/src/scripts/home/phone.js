import { SPRING, EXP, GHOST } from './core.js'
import { wv } from './shell.js'

/* Formal PH2 · phone (section "Answer from your pocket", Coming soon). Essence: pairing builds a private link between
   the Mac and the phone (scan the QR or type the code), then the phone mirrors the Mac's sessions and every state change
   on the Mac travels along that link to the phone's row.
   Mac: shell.js (wv) window + Settings · Phone exactly as src/renderer/settings/PhonePane.tsx and SettingsApp (en copy).
   Phone: ios/Wavi/Views/PairView.swift (Scan the QR code on your Mac, viewfinder, Notice, Enter pairing code) and
   SessionsView.swift (Sessions · connection line, Needs you first then projects, rows with glyph / title / time / action
   / project · branch / mark), Theme.swift tokens, iOS 26 floating tab bar (Sessions · Board). */
(() => {
  document.head.insertAdjacentHTML('beforeend', `<style id="f-6">
/* Settings sheet over the Mac window (SettingsDialog.module.css .scrim/.sheet, SettingsApp.module.css, PhonePane.module.css) */
.f6-scrim{position:absolute;inset:0;background:#00000066;z-index:20}
.f6-sheet{position:absolute;z-index:21;display:flex;overflow:hidden;border:1px solid var(--b2);border-radius:10px;background:var(--bg-app);box-shadow:0 16px 48px #00000080}
.f6-nav{flex:none;width:220px;display:flex;flex-direction:column;gap:2px;background:var(--bg-sidebar)}
.f6-nav h4{margin:0;padding:16px 16px 8px;font:500 16px/22px var(--ui)}
.f6-items{display:flex;flex-direction:column;gap:2px;padding:8px}
.f6-item{display:flex;align-items:center;gap:8px;height:32px;padding:0 8px;border-radius:5px;color:var(--t2)}
.f6-item[data-on]{background:var(--bg-selected);color:var(--t1)}
.f6-upd{margin-top:auto;display:flex;flex-direction:column;gap:12px;padding:8px 16px 16px}
.f6-upd b{font-weight:500}.f6-upd span{color:var(--t2)}
.f6-btn{display:inline-flex;align-items:center;justify-content:center;height:28px;padding:0 12px;border-radius:5px;background:var(--bg-selected);color:var(--t1);white-space:nowrap}
.f6-content{position:relative;flex:1;min-width:0}
.f6-close{position:absolute;right:8px;top:8px;z-index:2;cursor:pointer}
.f6-form{position:absolute;top:36px;display:flex;flex-direction:column}
.f6-form h3{margin:0;font:500 20px/28px var(--ui);letter-spacing:-.2px}
.f6-row{display:flex;align-items:center;gap:16px;min-height:40px;padding:4px 0;margin-top:24px}
.f6-row>.f6-lbl{flex:1}
.f6-tog{position:relative;width:28px;height:16px;border-radius:3px;background:var(--bg-selected);transition:background .15s}
.f6-tog i{position:absolute;top:2px;left:2px;width:12px;height:12px;border-radius:2px;background:var(--t2);transition:transform .15s,background .15s}
.f6-tog[data-on]{background:var(--t1)}.f6-tog[data-on] i{background:var(--bg-app);transform:translateX(12px)}
.f6-pair{display:flex;align-items:flex-start;gap:24px;margin-top:24px}
.f6-qr{flex:none;width:176px;height:176px;padding:12px;border-radius:10px;background:#fff;cursor:pointer}
.f6-qr svg{width:152px;height:152px}
.f6-code{display:flex;flex-direction:column;align-items:flex-start;gap:6px}
.f6-cap{font:400 13px/18px var(--ui);color:var(--t3)}
.f6-ct{font:500 22px/28px var(--mono)}
.f6-exp{font:400 12px/16px var(--mono);color:var(--t3);font-variant-numeric:tabular-nums}
.f6-code .f6-btn{margin-top:8px}
.f6-sec{display:flex;flex-direction:column;margin-top:40px}
.f6-sec>h5{margin:0 0 8px;font:500 13px/18px var(--ui);color:var(--t3)}
.f6-line{display:flex;align-items:center;gap:12px;min-height:40px}
.f6-lead{display:flex;flex:1;align-items:center;gap:8px;min-width:0;white-space:nowrap}
.f6-mono{font:400 12px/16px var(--mono);color:var(--t2);overflow:hidden;text-overflow:ellipsis}
.f6-meta{font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap}
.f6-on{display:flex;align-items:center;gap:6px;font:400 13px/18px var(--ui);color:var(--t2)}
.f6-ghost{height:28px;margin-right:-12px;padding:0 12px;display:inline-flex;align-items:center;border-radius:5px}
.f6-dev{color:var(--t2)}
/* the Mac sidebar rows answer a click once the phone is paired */
.f6-live .wv-row{cursor:pointer}.f6-live .wv-row:hover{background:var(--bg-hover)}.f6-live .wv-row.sel:hover{background:linear-gradient(135deg,#8fb6ff33,#f4f6ff33 38%,#ffd3e033 68%,#f2e2c233)}
.f6-flash{position:absolute;inset:0;border-radius:inherit;box-shadow:inset 0 0 0 1px #dfe6ff;pointer-events:none}

/* the private link */
.f6-lock{position:absolute;z-index:6;display:grid;place-items:center;width:30px;height:30px;border-radius:50%;background:#131317;color:#fff;box-shadow:inset 0 0 0 1px #ffffff2e,0 0 18px #dfe6ff55}
.f6-pk{position:absolute;left:0;top:0;z-index:7;display:grid;place-items:center;width:20px;height:20px;border-radius:50%;background:#fff;color:#0b0c10;box-shadow:0 0 14px #dfe6ffaa;pointer-events:none}
.f6-pk[data-s=needs_you]{background:#ff5fb0;color:#fff;box-shadow:0 0 14px #ff5fb0aa}
.f6-pk[data-s=done_unread]{background:#3dd68c;color:#04130b;box-shadow:0 0 14px #3dd68caa}
.f6-pk[data-s=running]{background:#5ea1ff;color:#fff;box-shadow:0 0 14px #5ea1ffaa}

/* iPhone 17 Pro, drawn at its 402×874 pt screen, scaled as one piece */
.f6-dev-wrap{position:absolute;z-index:8;width:422px;height:894px;transform-origin:0 0;cursor:grab;touch-action:none}
.f6-iphone{position:absolute;inset:0;border-radius:68px;background:linear-gradient(145deg,#4a4b50,#1d1e21 30%,#2c2d31 60%,#5a5b60);box-shadow:0 40px 80px -30px #000,0 0 0 1px #000,inset 0 0 0 1.5px #77787d}
.f6-iphone::before{content:'';position:absolute;inset:4px;border-radius:64px;background:#050505}
.f6-scr{--working:#5ea1ff;--attention:#ff5fb0;--attention-bg:#ff5fb01f;--done:#3dd68c;--error:#ff5c5c;--idle:#6b6b6b;--t4:#ffffff70;
  position:absolute;left:10px;top:10px;width:402px;height:874px;border-radius:58px;overflow:hidden;background:#000;color:#fff;
  font:400 17px/22px -apple-system,'SF Pro Text','SF Pro',system-ui,'Google Sans Variable',sans-serif;letter-spacing:-.2px;-webkit-font-smoothing:antialiased}
.f6-scr *{box-sizing:border-box}
.f6-scr svg{display:block;flex:none}
.f6-island{position:absolute;left:138px;top:11px;width:126px;height:37px;border-radius:19px;background:#000;z-index:9}
.f6-sb{position:absolute;left:0;right:0;top:0;height:54px;display:flex;align-items:center;justify-content:space-between;padding:4px 34px 0 50px;font:600 17px/22px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.4px;z-index:8}
.f6-sbi{display:flex;align-items:center;gap:6px}
.f6-bat{position:relative;width:26px;height:13px;border-radius:4px;border:1.2px solid #ffffff73}
.f6-bat::before{content:'';position:absolute;inset:1.5px;right:5px;border-radius:2px;background:#fff}
.f6-bat::after{content:'';position:absolute;right:-4px;top:4px;width:1.5px;height:4px;border-radius:1px;background:#ffffff73}
.f6-view{position:absolute;inset:0}
/* PairView */
.f6-pv{padding:102px 24px 50px;display:flex;flex-direction:column}
.f6-pv h2{margin:0;font:500 22px/28px -apple-system,'SF Pro Display',system-ui,sans-serif;letter-spacing:.35px}
.f6-vf{position:relative;margin:36px auto 0;width:280px;height:280px;border-radius:16px;overflow:hidden;background:#222}
.f6-cam{position:absolute;inset:0;background:radial-gradient(120% 90% at 30% 20%,#3a3b40,#17181b 60%,#0b0b0d);filter:blur(.3px)}
.f6-camqr{position:absolute;left:50%;top:50%;width:190px;height:190px;margin:-95px 0 0 -95px;padding:13px;border-radius:12px;background:#f4f4f4;opacity:0;transform:rotate(-4deg) scale(.9)}
.f6-camqr svg{width:100%;height:100%}
.f6-vfc{position:absolute;inset:0;pointer-events:none}
.f6-scan{position:absolute;left:24px;right:24px;top:24px;height:2px;border-radius:1px;background:#fff;box-shadow:0 0 12px #fff;opacity:0}
.f6-ntc{margin-top:24px;min-height:44px}
.f6-notice{display:flex;align-items:center;padding:12px;border-radius:10px;background:#5ea1ff1f;color:#5ea1ff;font:500 15px/20px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.2px}
.f6-pbtn{margin-top:auto;display:flex;align-items:center;justify-content:center;height:50px;border-radius:25px;background:#ffffff1c;font:500 16px/21px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.3px}
/* SessionsView */
.f6-nb{position:absolute;left:0;right:0;top:54px;height:54px;display:flex;align-items:center;justify-content:space-between;padding:0 16px;z-index:4}
.f6-glass{display:grid;place-items:center;width:44px;height:44px;border-radius:50%;background:#ffffff14;box-shadow:inset 0 1px 0 #ffffff26,inset 0 0 0 .5px #ffffff26;backdrop-filter:blur(12px)}
.f6-nt{display:flex;flex-direction:column;align-items:center;gap:2px}
.f6-nt b{font:600 17px/22px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.4px}
.f6-nt span{font:400 13px/18px -apple-system,'SF Pro Text',system-ui,sans-serif;color:#ffffff99;letter-spacing:-.08px}
.f6-list{position:absolute;left:0;right:0;top:108px;bottom:0;overflow:hidden}
.f6-gh{display:flex;align-items:baseline;gap:8px;padding:24px 16px 8px}
.f6-gh b{font:600 17px/22px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.4px}
.f6-gh span{font:400 13px/18px -apple-system,system-ui,sans-serif;color:#ffffff99}
.f6-gh[data-att] span{color:var(--attention)}
.f6-pr{position:relative;display:flex;gap:12px;align-items:flex-start;padding:12px 16px;transition:background .3s}
.f6-pr>.f6-g{padding-top:3px}
.f6-pc{flex:1;min-width:0;display:flex;flex-direction:column;gap:2px}
.f6-p1{display:flex;align-items:baseline;gap:8px}
.f6-p1 b{flex:1;min-width:0;font:500 16px/21px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f6-p1 i{font:400 13px/18px -apple-system,system-ui,sans-serif;font-style:normal;font-variant-numeric:tabular-nums;color:#ffffff99;white-space:nowrap}
.f6-p2{font:400 15px/20px -apple-system,'SF Pro Text',system-ui,sans-serif;letter-spacing:-.23px;color:#ffffff99;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f6-pr[data-s=needs_you] .f6-p2{color:var(--attention)}
.f6-p3{display:flex;align-items:center;gap:8px;font:400 13px/18px -apple-system,system-ui,sans-serif;color:#ffffff99}
.f6-p3 span{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.f6-p3 em{display:flex;color:#fff}
.f6-pr[data-hit]{background:#ffffff0f}
.f6-tab{position:absolute;left:50%;bottom:30px;z-index:5;display:flex;gap:2px;padding:4px;margin-left:-104px;width:208px;height:62px;border-radius:31px;background:#1c1c1ecc;backdrop-filter:blur(18px);box-shadow:inset 0 1px 0 #ffffff22,inset 0 0 0 .5px #ffffff26,0 8px 24px #0008}
.f6-tab span{flex:1;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:3px;border-radius:27px;font:500 10px/12px -apple-system,system-ui,sans-serif;color:#fff}
.f6-tab span[data-on]{background:#ffffff1f;color:#5ea1ff}
@media (prefers-reduced-motion:reduce){.f6-pk{display:none}}
</style>`)

  const W = wv
  const MAC = 'Jacob’s MacBook Pro', IPHONE = 'Jacob’s iPhone'
  const PI = (d, s = 16, extra = '') => `<svg width="${s}" height="${s}" viewBox="0 0 256 256" fill="currentColor" ${extra}><path d="${d}"/></svg>`
  // Phosphor Fill (MIT) glyphs the shell does not carry: settings nav (glyphs.ts Palette/Bot/Command), lock
  const P = {
    palette: 'M200.77,53.89A103.27,103.27,0,0,0,128,24h-1.07A104,104,0,0,0,24,128c0,43,26.58,79.06,69.36,94.17A32,32,0,0,0,136,192a16,16,0,0,1,16-16h46.21a31.81,31.81,0,0,0,31.2-24.88,104.43,104.43,0,0,0,2.59-24A103.28,103.28,0,0,0,200.77,53.89ZM84,168a12,12,0,1,1,12-12A12,12,0,0,1,84,168Zm0-56a12,12,0,1,1,12-12A12,12,0,0,1,84,112Zm44-24a12,12,0,1,1,12-12A12,12,0,0,1,128,88Zm44,24a12,12,0,1,1,12-12A12,12,0,0,1,172,112Z',
    bot: 'M200,48H136V16a8,8,0,0,0-16,0V48H56A32,32,0,0,0,24,80V192a32,32,0,0,0,32,32H200a32,32,0,0,0,32-32V80A32,32,0,0,0,200,48ZM172,96a12,12,0,1,1-12,12A12,12,0,0,1,172,96ZM96,184H80a16,16,0,0,1,0-32H96ZM84,120a12,12,0,1,1,12-12A12,12,0,0,1,84,120Zm60,64H112V152h32Zm32,0H160V152h16a16,16,0,0,1,0,32Z',
    command: 'M116,116h24v24H116ZM86,72a14,14,0,0,0,0,28h14V86A14,14,0,0,0,86,72Zm98,14a14,14,0,0,0-28,0v14h14A14,14,0,0,0,184,86ZM72,170a14,14,0,0,0,28,0V156H86A14,14,0,0,0,72,170ZM224,48V208a16,16,0,0,1-16,16H48a16,16,0,0,1-16-16V48A16,16,0,0,1,48,32H208A16,16,0,0,1,224,48Zm-68,92V116h14a30,30,0,1,0-30-30v14H116V86a30,30,0,1,0-30,30h14v24H86a30,30,0,1,0,30,30V156h24v14a30,30,0,1,0,30-30Zm0,30a14,14,0,1,0,14-14H156Z',
    lock: 'M208,80H176V56a48,48,0,0,0-96,0V80H48A16,16,0,0,0,32,96V208a16,16,0,0,0,16,16H208a16,16,0,0,0,16-16V96A16,16,0,0,0,208,80ZM96,56a32,32,0,0,1,64,0V80H96Z',
    // ios/Wavi/Assets.xcassets/Icons (the phone's own set)
    user: 'M230.93 220a8 8 0 0 1-6.93 4H32a8 8 0 0 1-6.92-12c15.23-26.33 38.7-45.21 66.09-54.16a72 72 0 1 1 73.66 0c27.39 8.95 50.86 27.83 66.09 54.16A8 8 0 0 1 230.93 220Z',
    plus: 'M228 128a12 12 0 0 1-12 12H140v76a12 12 0 0 1-24 0V140H40a12 12 0 0 1 0-24h76V40a12 12 0 0 1 24 0v76h76A12 12 0 0 1 228 128Z',
    msg: 'M232 64V192a16 16 0 0 1-16 16H83l-32.6 28.16-.09.07A15.89 15.89 0 0 1 40 240a16.05 16.05 0 0 1-6.79-1.52A15.84 15.84 0 0 1 24 224V64A16 16 0 0 1 40 48H216A16 16 0 0 1 232 64Z',
    board: 'M120 56v48a16 16 0 0 1-16 16H56a16 16 0 0 1-16-16V56A16 16 0 0 1 56 40h48A16 16 0 0 1 120 56Zm80-16H152a16 16 0 0 0-16 16v48a16 16 0 0 0 16 16h48a16 16 0 0 0 16-16V56A16 16 0 0 0 200 40Zm-96 96H56a16 16 0 0 0-16 16v48a16 16 0 0 0 16 16h48a16 16 0 0 0 16-16V152A16 16 0 0 0 104 136Zm96 0H152a16 16 0 0 0-16 16v48a16 16 0 0 0 16 16h48a16 16 0 0 0 16-16V152A16 16 0 0 0 200 136Z'
  }

  // A QR-shaped module grid (finder patterns + seeded modules): the real tile is a code of the pairing link
  const qrSvg = (seed) => {
    const N = 33, on = []
    let s = seed
    const rnd = () => (s = (s * 9301 + 49297) % 233280) / 233280
    const fin = (x, y) => (x < 8 && y < 8) || (x > N - 9 && y < 8) || (x < 8 && y > N - 9)
    const ring = (x0, y0, x, y) => { const e = Math.max(Math.abs(x - x0 - 3), Math.abs(y - y0 - 3)); return e !== 2 && e <= 3 }
    for (let y = 0; y < N; y++) for (let x = 0; x < N; x++) {
      let v
      if (fin(x, y)) v = (x < 7 && y < 7 && ring(0, 0, x, y)) || (x > N - 8 && y < 7 && ring(N - 7, 0, x, y)) || (x < 7 && y > N - 8 && ring(0, N - 7, x, y))
      else if (y === 6 || x === 6) v = (x + y) % 2 === 0
      else if (x >= N - 9 && x <= N - 5 && y >= N - 9 && y <= N - 5) v = Math.max(Math.abs(x - (N - 7)), Math.abs(y - (N - 7))) !== 1
      else v = rnd() < 0.48
      if (v) on.push(`M${x} ${y}h1v1h-1z`)
    }
    return `<svg viewBox="0 0 ${N} ${N}" shape-rendering="crispEdges"><path d="${on.join('')}" fill="#000"/></svg>`
  }

  const age = (sec) => sec < 60 ? `${sec}s` : sec < 3600 ? `${Math.floor(sec / 60)}m` : `${Math.floor(sec / 3600)}h`
  const SESS0 = [
    { id: 'cookie', project: 'acme-web', title: 'Auth cookies', branch: 'jacob/cookies', agent: 'claude', status: 'running', action: 'Editing src/auth/session.ts', ask: 'Allow pnpm prisma migrate dev?', t: 240 },
    { id: 'checkout', project: 'acme-web', title: 'Checkout performance', branch: 'jacob/checkout-perf', agent: 'codex', status: 'running', action: 'Running pnpm test checkout', ask: 'Allow pnpm bench?', t: 720 },
    { id: 'nav', project: 'acme-web', title: 'Fix mobile nav jitter', branch: 'jacob/mobile-nav', agent: 'gemini', status: 'done_unread', action: null, ask: 'Allow pnpm e2e mobile?', t: 120 },
    { id: 'pricing', project: 'wavi-site', title: 'Pricing page copy', branch: 'jacob/pricing', agent: 'claude', status: 'needs_you', action: 'Allow pnpm build?', ask: 'Allow pnpm build?', t: 180, run: 'Building the pricing page' },
    { id: 'graph', project: 'wavi-site', title: 'Git graph layout', branch: 'jacob/graph-layout', agent: 'cursor', status: 'error', action: 'pnpm build failed · 2 errors', ask: 'Allow pnpm build?', t: 180 }
  ]
  const PROJ = [['acme-web', 1], ['wavi-site', 2]]
  const RUN_ACTION = { cookie: 'Editing src/auth/session.ts', checkout: 'Running pnpm bench', nav: 'Reading src/components/Nav.tsx', pricing: 'Building the pricing page', graph: 'Reading src/git/layout.ts' }

  EXP.PH2 = {
    big: true,
    dur: 30,
    label: 'PH2 扫一下就连上',
    note: '<b>本质：</b>配对是在 Mac 和手机之间建一条只属于你的加密链路，之后手机照着 Mac 显示。<b>出场：</b>Mac 上打开 Settings · Phone，打开 Allow phone connections，二维码和配对码出现；手机是真实的配对页（Scan the QR code on your Mac）。手机对准二维码，取景框里出现那张码，Pairing with … 之后两端的钥匙在链路中点合成一把锁，链路变实；会话一条条沿链路过去，手机上排成真实的 Sessions 列表（Needs you 在前，再按项目）。Mac 上出现 Paired devices，配对码作废换新。<b>交互：</b>把手机拖到二维码上，或者直接点二维码；配对后点 Mac 侧栏任一行，它的状态沿链路传到手机那一行。',
    async play(cv, run) {
      const S = SESS0.map((s) => ({ ...s }))
      // ---------- Mac window (1:1) ----------
      const MW = { x: 10, y: 24, w: 850, h: 720 }
      const win = W.window(cv, MW)
      win.el.style.opacity = '0'
      const projects = PROJ.map(([name, colour]) => ({ name, colour, sessions: S.filter((s) => s.project === name).map((s) => ({ id: s.id, title: s.title, branch: s.status === 'needs_you' ? s.ask : s.branch, status: s.status, agent: s.agent, time: age(s.t), selected: s.id === 'cookie' })) }))
      const sb = W.sidebar(win.side, { projects })
      W.header(win.main, { title: 'Auth cookies', branch: 'jacob/cookies', git: 'Commit' })
      W.terminal(win.main, { lines: [
        '<span class="w">Claude Code</span> <span class="d">v2.1.304</span>',
        '',
        '<span class="s">›</span> move sessions to signed cookies and add a migration',
        '',
        '<span class="w">⏺</span> Read(src/auth/session.ts)',
        '  <span class="d">⎿  Read 84 lines</span>',
        '<span class="w">⏺</span> Update(src/auth/session.ts)',
        '  <span class="d">⎿  Updated with</span> <span class="g">+42</span> <span class="r">-18</span>',
        '<span class="w">⏺</span> Bash(pnpm test auth)',
        '  <span class="d">⎿</span>  <span class="g">14 passed</span>',
        '<span class="w">⏺</span> Write(prisma/migrations/0042_signed_cookie.sql)',
        '',
        '<span class="b">✻</span> <span class="s">Writing the migration… (1m 12s)</span>'
      ] })
      // the settings sheet (SettingsDialog: min(1200, w−96) × min(800, h−96), centred; scrim over the whole window)
      const SW = MW.w - 96, SH = MW.h - 96
      const scrim = W.put(win.el, `<div class="f6-scrim" style="opacity:0"></div>`)
      const NAV = [['palette', 'Appearance'], ['bot', 'Agents'], ['Gauge', 'Usage'], ['GitBranch', 'Worktree'], ['Workflow', 'Automation'], ['Smartphone', 'Phone'], ['command', 'Shortcuts']]
      const navIcon = (k) => P[k] ? PI(P[k]) : W.icon(k)
      const FORM = Math.min(460, SW - 220 - 80)
      const sheet = W.put(win.el, `<div class="f6-sheet" style="left:${(MW.w - SW) / 2}px;top:${(MW.h - SH) / 2}px;width:${SW}px;height:${SH}px;opacity:0">
        <div class="f6-nav"><h4>Settings</h4><div class="f6-items">${NAV.map(([k, l]) => `<div class="f6-item"${l === 'Phone' ? ' data-on' : ''}>${navIcon(k)}<span>${l}</span></div>`).join('')}</div>
          <div class="f6-upd"><div><b>Wavi</b> <span>0.24.0</span></div><span class="f6-btn">Check for updates</span></div></div>
        <div class="f6-content"><span class="wv-ib f6-close" title="Close settings (Esc)">${W.icon('X')}</span>
          <div class="f6-form" style="left:${(SW - 220 - FORM) / 2}px;width:${FORM}px"><h3>Phone</h3>
            <div class="f6-row"><span class="f6-lbl">Allow phone connections</span><span class="f6-tog"><i></i></span></div>
            <div class="f6-pairing" style="display:none"><div class="f6-pair"><div class="f6-qr">${qrSvg(7)}</div>
              <div class="f6-code"><span class="f6-cap">Pairing code</span><span class="f6-ct">7KQ-4MX</span><span class="f6-exp">Expires in 5:00</span><span class="f6-btn">New code</span></div></div>
              <div class="f6-sec"><h5>Addresses</h5>
                <div class="f6-line"><span class="f6-lead"><span>Tailscale</span><span class="f6-mono">jacobs-macbook-pro.tail4c2e.ts.net</span></span><span class="f6-meta">Published</span></div>
                <div class="f6-line"><span class="f6-lead"><span>Local network</span><span class="f6-mono">192.168.1.24:64840</span></span><span class="f6-meta">Same Wi-Fi</span></div></div>
              <div class="f6-sec f6-devs" style="display:none"><h5>Paired devices</h5>
                <div class="f6-line"><span class="f6-lead"><span class="f6-dev">${W.icon('Smartphone')}</span><span>${IPHONE}</span></span><span class="f6-on">${W.glyph('done_unread')}<span>Online</span></span><span class="f6-ghost">Revoke</span></div></div>
            </div></div></div></div>`)
      const tog = sheet.querySelector('.f6-tog'), pairing = sheet.querySelector('.f6-pairing'), qr = sheet.querySelector('.f6-qr')
      const codeEl = sheet.querySelector('.f6-ct'), expEl = sheet.querySelector('.f6-exp'), devs = sheet.querySelector('.f6-devs'), closeBtn = sheet.querySelector('.f6-close')

      // ---------- the phone (402×874 pt screen, scaled as one piece) ----------
      const K = 0.74, PX = 1280 - 12 - 422 * K, PY = (768 - 894 * K) / 2
      const wrap = run.add(`<div class="f6-dev-wrap" style="left:${PX}px;top:${PY}px;transform:scale(${K});opacity:0"><div class="f6-iphone"></div>
        <div class="f6-scr"><div class="f6-island"></div>
          <div class="f6-sb"><span>9:41</span><span class="f6-sbi"><svg width="18" height="12" viewBox="0 0 18 12" fill="#fff"><rect x="0" y="8" width="3" height="4" rx="1"/><rect x="5" y="5.5" width="3" height="6.5" rx="1"/><rect x="10" y="3" width="3" height="9" rx="1"/><rect x="15" y="0" width="3" height="12" rx="1"/></svg>${PI('M244.35,92.8l-104,125.43A15.93,15.93,0,0,1,128,224h0a15.93,15.93,0,0,1-12.31-5.77L11.65,92.8A15.65,15.65,0,0,1,8.11,80.91,15.93,15.93,0,0,1,14.28,70.1,186.67,186.67,0,0,1,128,32,186.67,186.67,0,0,1,241.72,70.1a15.93,15.93,0,0,1,6.17,10.81A15.65,15.65,0,0,1,244.35,92.8Z', 17)}<span class="f6-bat"></span></span></div>
          <div class="f6-view f6-pv"><h2>Scan the QR code on your Mac</h2>
            <div class="f6-vf"><div class="f6-cam"></div><div class="f6-camqr">${qrSvg(7)}</div><div class="f6-scan"></div>
              <svg class="f6-vfc" viewBox="0 0 280 280" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round">${[[12, 12, 1, 1], [268, 12, -1, 1], [268, 268, -1, -1], [12, 268, 1, -1]].map(([x, y, dx, dy]) => `<path d="M${x} ${y + dy * 38}V${y + dy * 16}Q${x} ${y} ${x + dx * 16} ${y}H${x + dx * 38}"/>`).join('')}</svg></div>
            <div class="f6-ntc"></div>
            <div class="f6-pbtn">Enter pairing code</div></div>
        </div></div>`)
      const scr = wrap.querySelector('.f6-scr'), pv = wrap.querySelector('.f6-pv'), camqr = wrap.querySelector('.f6-camqr'), scanLine = wrap.querySelector('.f6-scan'), vf = wrap.querySelector('.f6-vf')

      // ---------- entrance ----------
      run.fx(win.el, [{ opacity: 0, transform: 'translateY(16px)' }, { opacity: 1, transform: 'none' }], { duration: 700 })
      run.fx(wrap, [{ opacity: 0, transform: `translateY(28px) scale(${K})` }, { opacity: 1, transform: `scale(${K})` }], { duration: 800, delay: 250, easing: SPRING })
      await run.wait(700)
      run.fx(scrim, [{ opacity: 0 }, { opacity: 1 }], { duration: 260 })
      await run.anim(sheet, [{ opacity: 0, transform: 'scale(.97)' }, { opacity: 1, transform: 'none' }], { duration: 260 })
      await run.wait(500)
      tog.setAttribute('data-on', '')
      await run.wait(260)
      pairing.style.display = ''
      run.fx(sheet.querySelector('.f6-sec'), [{ opacity: 0 }, { opacity: 1 }], { duration: 400, delay: 300 })
      await run.anim(qr, [{ clipPath: 'inset(0 0 100% 0)' }, { clipPath: 'inset(0 0 0% 0)' }], { duration: 650, easing: 'steps(22, end)' })
      let left = 300
      run.every(1000, () => { if (left > 0) left--; expEl.textContent = `Expires in ${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}` })

      // ---------- pairing: drag the phone onto the code, or click the code; the ghost drags otherwise ----------
      let paired = false, onPair
      const pairNow = new Promise((r) => { onPair = r })
      const near = () => { const a = run.at(vf), b = run.at(qr); return Math.hypot(a.x - b.x, a.y - b.y) < 150 }
      const seeQr = (on) => run.fx(camqr, [{ opacity: on ? 0 : 1 }, { opacity: on ? 1 : 0 }], { duration: 200 })
      run.on(qr, 'pointerdown', () => { if (!paired) { paired = true; onPair('click') } })
      run.on(wrap, 'pointerdown', (e) => {
        if (paired) return
        e.preventDefault()
        const c = cv.getBoundingClientRect(), k = c.width / cv.offsetWidth, x0 = e.clientX, y0 = e.clientY
        wrap.style.cursor = 'grabbing'
        let seen = false
        const move = (ev) => { wrap.style.translate = `${(ev.clientX - x0) / k}px ${(ev.clientY - y0) / k}px`; const n = near(); if (n !== seen) { seen = n; seeQr(n) } }
        const up = () => {
          window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); wrap.style.cursor = ''
          if (near() && !paired) { paired = true; onPair('drag') } else { if (seen) seeQr(false); run.fx(wrap, [{ translate: wrap.style.translate || '0px 0px' }, { translate: '0px 0px' }], { duration: 450, easing: SPRING, fill: 'none' }); wrap.style.translate = '' }
        }
        window.addEventListener('pointermove', move); window.addEventListener('pointerup', up)
        run.cleanups.push(() => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up) })
      })
      qr.classList.add('hot')
      const who = await Promise.race([pairNow, run.wait(3200).then(() => 'ghost')]); run.check()
      qr.classList.remove('hot')
      paired = true
      const scan = async () => {
        await run.anim(scanLine, [{ opacity: 1, transform: 'translateY(0)' }, { opacity: 1, transform: 'translateY(230px)' }, { opacity: 0, transform: 'translateY(230px)' }], { duration: 700 })
      }
      if (who === 'ghost') {
        const g = run.ghostEl || (run.ghostEl = run.add(GHOST))
        const grip = { x: PX + 200 * K, y: PY + 760 * K }
        await run.anim(g, [{ transform: `translate(${grip.x + 120}px,${grip.y + 40}px)` }, { transform: `translate(${grip.x}px,${grip.y}px)` }], { duration: 600 })
        const a = run.at(vf), b = run.at(qr), dx = b.x - a.x, dy = b.y - a.y
        setTimeout(() => run.alive && seeQr(true), 620)
        await Promise.all([
          run.anim(wrap, [{ translate: '0px 0px', rotate: '0deg' }, { translate: `${dx}px ${dy}px`, rotate: '-5deg' }], { duration: 950, easing: 'cubic-bezier(.5,0,.2,1)' }),
          run.anim(g, [{ transform: `translate(${grip.x}px,${grip.y}px)` }, { transform: `translate(${grip.x + dx}px,${grip.y + dy}px)` }], { duration: 950, easing: 'cubic-bezier(.5,0,.2,1)' })
        ])
        await scan()
        run.ghostAt = { x: grip.x, y: grip.y }
        run.fx(g, [{ transform: `translate(${grip.x + dx}px,${grip.y + dy}px)` }, { transform: `translate(${grip.x}px,${grip.y}px)` }], { duration: 700, easing: SPRING })
        await run.anim(wrap, [{ translate: `${dx}px ${dy}px`, rotate: '-5deg' }, { translate: '0px 0px', rotate: '0deg' }], { duration: 700, easing: SPRING })
      } else {
        if (who === 'click') seeQr(true)
        await scan()
        const tr = wrap.style.translate || '0px 0px'; wrap.style.translate = ''
        await run.anim(wrap, [{ translate: tr }, { translate: '0px 0px' }], { duration: 600, easing: SPRING })
      }
      wrap.getAnimations().forEach((x) => { if (x.effect?.getKeyframes?.()[0]?.translate !== undefined) x.cancel() })
      wrap.style.translate = ''; wrap.style.cursor = 'default'
      // from here × closes Settings at once (the rows keep syncing to the phone)
      let closeEarly = false
      run.on(closeBtn, 'pointerdown', () => { closeEarly = true })
      const ntc = wrap.querySelector('.f6-ntc')
      ntc.innerHTML = `<div class="f6-notice">Pairing with ${MAC}</div>`
      run.fx(ntc.firstChild, [{ opacity: 0, transform: 'translateY(6px)' }, { opacity: 1, transform: 'none' }], { duration: 300 })

      // ---------- the link: one key each way, a lock where they meet ----------
      const svg = run.svg()
      const A = { x: MW.x + MW.w + 2, y: 384 }, B = { x: PX + 4, y: 384 }
      const link = run.path(svg, `M${A.x} ${A.y} C ${A.x + 40} ${A.y - 34}, ${B.x - 40} ${B.y - 34}, ${B.x} ${B.y}`, 'stroke="#ffffff66" stroke-width="1.5" stroke-dasharray="3 5" stroke-linecap="round"')
      await run.draw(link, 450); link.style.strokeDasharray = ''
      const key = () => run.add(`<div class="f6-pk">${PI('M216.57,39.43A80,80,0,0,0,83.91,120.78L28.69,176A15.86,15.86,0,0,0,24,187.31V216a16,16,0,0,0,16,16H72a8,8,0,0,0,8-8V208H96a8,8,0,0,0,8-8V184h16a8,8,0,0,0,5.66-2.34l9.56-9.57A79.73,79.73,0,0,0,160,176h.1A80,80,0,0,0,216.57,39.43ZM180,92a16,16,0,1,1,16-16A16,16,0,0,1,180,92Z', 11)}</div>`)
      const k1 = key(), k2 = key()
      await Promise.all([run.travel(k1, link, 750), run.travel(k2, link, 750, true)])
      k1.remove(); k2.remove()
      const mid = link.getPointAtLength(link.getTotalLength() / 2)
      const lock = run.add(`<div class="f6-lock" style="left:${mid.x - 15}px;top:${mid.y - 15}px">${PI(P.lock, 13)}</div>`)
      run.fx(lock, [{ opacity: 0, transform: 'scale(.3)' }, { opacity: 1, transform: 'none' }], { duration: 480, easing: SPRING })
      link.setAttribute('stroke', '#dfe6ff'); link.setAttribute('stroke-width', '1.75'); link.removeAttribute('stroke-dasharray')
      run.fx(link, [{ opacity: .3 }, { opacity: 1 }], { duration: 500 })
      await run.wait(350)

      // Mac: the phone is listed, and the code is spent (one phone per code): a fresh one replaces it
      devs.style.display = ''
      run.fx(devs, [{ opacity: 0, transform: 'translateY(6px)' }, { opacity: 1, transform: 'none' }], { duration: 400 })
      run.fx(qr, [{ opacity: 1 }, { opacity: .15 }, { opacity: 1 }], { duration: 700 })
      setTimeout(() => { if (!run.alive) return; qr.innerHTML = qrSvg(19); codeEl.textContent = 'R9T-2HV'; left = 300; expEl.textContent = 'Expires in 5:00' }, 350)

      // ---------- phone: the Sessions list, filled row by row along the link ----------
      const list = []
      const sv = W.put(scr, `<div class="f6-view" style="opacity:0">
        <div class="f6-nb"><span class="f6-glass">${PI(P.user, 20)}</span><span class="f6-nt"><b>Sessions</b><span>${MAC} · LAN</span></span><span class="f6-glass">${PI(P.plus, 20)}</span></div>
        <div class="f6-list"></div>
        <div class="f6-tab"><span data-on>${PI(P.msg, 22)}Sessions</span><span>${PI(P.board, 22)}Board</span></div></div>`)
      const listEl = sv.querySelector('.f6-list')
      const rowHtml = (s, withProject) => `<div class="f6-pr" data-id="${s.id}" data-s="${s.status}"><span class="f6-g">${W.glyph(s.status)}</span><div class="f6-pc">
        <div class="f6-p1"><b>${s.title}</b><i>${s.status === 'needs_you' ? `waiting ${age(s.t)}` : age(s.t)}</i></div>
        <div class="f6-p2">${s.status === 'needs_you' ? s.ask : s.action || W.WORD[s.status]}</div>
        <div class="f6-p3"><span>${withProject ? `${s.project} · ` : ''}${s.branch}</span><em>${W.mark(s.agent, 14)}</em></div></div></div>`
      // SessionsView's grouping (Format.swift groupSessions): Needs you first (with the project), then each project
      const render = () => {
        const shown = S.filter((s) => list.includes(s.id))
        const need = shown.filter((s) => s.status === 'needs_you')
        let html = need.length ? `<div class="f6-gh" data-att><b>Needs you</b><span>${need.length}</span></div>${need.map((s) => rowHtml(s, true)).join('')}` : ''
        for (const [p] of PROJ) {
          const rows = shown.filter((s) => s.project === p && s.status !== 'needs_you')
          if (rows.length) html += `<div class="f6-gh" data-p="${p}"><b>${p}</b><span>${rows.length}</span></div>${rows.map((s) => rowHtml(s, false)).join('')}`
        }
        // FLIP: rows and headers slide from where they were
        const before = new Map([...listEl.children].map((el) => [el.dataset.id || `h:${el.dataset.p || 'need'}`, el.getBoundingClientRect().top]))
        listEl.innerHTML = html
        const k = cv.getBoundingClientRect().width / cv.offsetWidth * K
        for (const el of listEl.children) {
          const id = el.dataset.id || `h:${el.dataset.p || 'need'}`
          const t0 = before.get(id)
          if (t0 === undefined) run.fx(el, [{ opacity: 0, transform: 'translateY(10px)' }, { opacity: 1, transform: 'none' }], { duration: 380 })
          else { const dy = (t0 - el.getBoundingClientRect().top) / k; if (Math.abs(dy) > 1) run.fx(el, [{ transform: `translateY(${dy}px)` }, { transform: 'none' }], { duration: 520, easing: 'cubic-bezier(.3,.8,.2,1)' }) }
        }
      }
      const packet = (st) => { const p = run.add(`<div class="f6-pk" data-s="${st || ''}">${PI(P.lock, 10)}</div>`); return run.travel(p, link, 620).then(() => p.remove()) }
      await run.wait(300)
      run.fx(pv, [{ opacity: 1 }, { opacity: 0 }], { duration: 300 })
      await run.anim(sv, [{ opacity: 0, transform: 'translateX(24px)' }, { opacity: 1, transform: 'none' }], { duration: 380 })
      pv.style.display = 'none'
      const order = ['pricing', 'cookie', 'checkout', 'nav', 'graph']
      for (const id of order) {
        const row = sb.rows.get(id)
        if (row) run.fx(row, [{ background: '#ffffff1f' }, { background: '#ffffff00' }], { duration: 600 })
        await packet()
        list.push(id); render()
        await run.wait(90)
      }
      await run.wait(500)

      // ---------- close Settings; the sidebar answers clicks from here on ----------
      if (!closeEarly) await run.act(closeBtn, { ms: 1400 })
      run.fx(scrim, [{ opacity: 1 }, { opacity: 0 }], { duration: 220 })
      await run.anim(sheet, [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'scale(.97)' }], { duration: 220 })
      sheet.style.display = 'none'; scrim.style.display = 'none'
      win.el.classList.add('f6-live')

      const NEXT = { running: 'needs_you', needs_you: 'running', done_unread: 'running', error: 'running', idle: 'running' }
      let busy = 0
      const change = async (id) => {
        const s = S.find((x) => x.id === id); if (!s) return
        s.status = NEXT[s.status] || 'running'; s.t = 0
        if (s.status === 'running') s.action = RUN_ACTION[id]
        const row = sb.rows.get(id)
        row.dataset.s = s.status
        row.querySelector('.wv-gl').innerHTML = W.glyph(s.status)
        if (s.status === 'needs_you') { row.setAttribute('data-att', ''); row.querySelector('.wv-br').textContent = s.ask } else { row.removeAttribute('data-att'); row.querySelector('.wv-br').textContent = s.branch }
        const t = row.querySelector('.wv-time'); if (t) t.textContent = '0s'
        const fl = W.put(row, '<i class="f6-flash"></i>'); run.fx(fl, [{ opacity: 1 }, { opacity: 0 }], { duration: 700 }); setTimeout(() => fl.remove(), 720)
        busy++
        await packet(s.status)
        busy--
        render()
        const pr = listEl.querySelector(`[data-id="${id}"]`)
        if (pr) { pr.setAttribute('data-hit', ''); setTimeout(() => pr.removeAttribute('data-hit'), 900) }
      }
      for (const [id, r] of sb.rows) run.on(r, 'click', () => change(id).catch(() => {}))
      // the clock keeps going on both sides
      run.every(1000, () => {
        S.forEach((s) => { s.t++ })
        for (const s of S) {
          const t = sb.rows.get(s.id)?.querySelector('.wv-time'); if (t) t.textContent = age(s.t)
          const p = listEl.querySelector(`[data-id="${s.id}"] .f6-p1 i`); if (p) p.textContent = s.status === 'needs_you' ? `waiting ${age(s.t)}` : age(s.t)
        }
      })

      // the ghost shows it twice: Checkout performance asks on the Mac (it moves into Needs you on the phone),
      // then Pricing page copy is answered on the Mac (it leaves Needs you)
      for (const id of ['checkout', 'pricing']) {
        const row = sb.rows.get(id)
        const who2 = await run.act(row, { ms: 1600 })
        if (who2 === 'ghost') await change(id)
        else await run.wait(700)
        await run.wait(1400)
      }
      await run.wait(4200)
      while (busy) await run.wait(200)
    }
  }
})()
