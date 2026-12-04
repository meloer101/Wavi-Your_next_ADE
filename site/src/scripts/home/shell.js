/* Wavi window, drawn from the real app (dark solid palette, PRD v1.263): sizes, colours and type from
   src/renderer/styles/tokens.css and the components' CSS modules; English labels from their `en` messages; icons are
   Phosphor (MIT) as in src/renderer/ui/glyphs.ts. Every primitive builds DOM inside a parent and returns its nodes, so
   core.js's Run helpers (add, anim, at, act…) work on them. Canvas units are CSS px of the drawn window. */
import { ICONS } from './icons.js'
import { MARK } from './marks.js'

const CSS = `
.wv-win{--bg-sidebar:#070708;--bg-app:#0d0d10;--bg-raised:#131317;--bg-section:#15151a;--bg-hover:#ffffff0d;--bg-selected:#ffffff13;
--b1:#ffffff12;--b2:#ffffff1c;--b3:#ffffff2e;--t1:#fff;--t2:#bcbdc6;--t3:#87888f;--t4:#4b4c53;--term:#e4e4e8;
--working:#5ea1ff;--attention:#ff5fb0;--attention-bg:#ff5fb01f;--done:#3dd68c;--error:#ff5c5c;--idle:#6b6b6b;--add:#3dd68c;--del:#ff5c5c;
--card-edge:inset 0 1px 0 #ffffff12,inset 0 0 0 1px #ffffff12;--float-edge:inset 0 1px 0 #ffffff14,inset 0 0 0 1px #ffffff1c;
--ui:'Google Sans Variable','Google Sans',Inter,system-ui,'PingFang SC',sans-serif;--mono:'JetBrains Mono Variable','JetBrains Mono',ui-monospace,monospace;
position:absolute;border-radius:16px;background:var(--bg-sidebar);overflow:hidden;font:400 14px/20px var(--ui);color:var(--t1);letter-spacing:0;text-align:left;
box-shadow:0 0 0 .5px #000,inset 0 0 0 1px #ffffff1a,0 40px 90px -30px #000,0 12px 30px -12px #000c;-webkit-font-smoothing:antialiased;font-optical-sizing:auto}
.wv-win *{box-sizing:border-box}
.wv-win svg{display:block;flex:none}
.wv-lights{position:absolute;left:16px;top:17px;display:flex;gap:8px;z-index:3}
.wv-lights i{width:12px;height:12px;border-radius:50%;box-shadow:inset 0 0 0 .5px #0000004d}
.wv-lights i:nth-child(1){background:#ff5f57}.wv-lights i:nth-child(2){background:#febc2e}.wv-lights i:nth-child(3){background:#28c840}
.wv-side{position:absolute;left:0;top:0;bottom:0;width:264px;display:flex;flex-direction:column}
.wv-sbar{flex:none;height:36px;display:flex;align-items:center;justify-content:flex-end;gap:4px;padding:12px 8px 0 16px}
.wv-ib{flex:none;display:grid;place-items:center;width:28px;height:28px;border-radius:5px;color:var(--t2)}
.wv-ib[data-on]{background:var(--bg-selected);color:var(--t1)}
.wv-nav{flex:none;display:flex;flex-direction:column;gap:2px;padding:4px 8px 8px}
.wv-foot{flex:none;display:flex;flex-direction:column;gap:2px;padding:8px 8px 12px}
.wv-ni{display:flex;align-items:center;gap:8px;height:32px;padding:0 8px;border-radius:5px;color:var(--t1)}
.wv-ni[data-on]{background:var(--bg-selected)}
.wv-ni>span{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-ni>em{font:400 13px/18px var(--ui);font-style:normal;color:var(--t2);display:inline-flex;align-items:center;gap:4px;font-variant-numeric:tabular-nums}
.wv-sess{flex:1;min-height:0;display:flex;flex-direction:column;gap:16px;padding:8px;overflow:hidden}
.wv-grp{display:flex;flex-direction:column;gap:2px}
.wv-ph{display:flex;align-items:center;gap:8px;height:28px;padding:6px 8px;font:600 14px/20px var(--ui)}
.wv-row{position:relative;display:flex;flex-direction:column;gap:4px;padding:6px 8px 6px 32px;border-radius:5px;z-index:1}
.wv-row[data-depth='1']{padding-left:48px}
.wv-row.sel{border-radius:10px;background:linear-gradient(135deg,#8fb6ff33,#f4f6ff33 38%,#ffd3e033 68%,#f2e2c233)}
.wv-row.sel::before{content:'';position:absolute;inset:0;padding:1px;border-radius:inherit;background:linear-gradient(90deg,#2f47e873,#e2452c73,#f2c23073);-webkit-mask:linear-gradient(#000 0 0) content-box,linear-gradient(#000 0 0);-webkit-mask-composite:xor;mask-composite:exclude;pointer-events:none}
.wv-l{position:relative;display:flex;align-items:center;gap:4px;min-width:0;height:18px}
.wv-l:first-child{height:20px}
.wv-gl{position:absolute;left:-24px;top:0;width:16px;height:20px;display:flex;align-items:center;justify-content:center}
.wv-row .wv-tt{flex:0 1 auto;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-row .wv-br{flex:0 1 auto;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font:400 13px/18px var(--ui);color:var(--t3)}
.wv-row[data-att] .wv-br{color:var(--attention)}
.wv-time{flex:none;margin-left:auto;padding-left:4px;font:400 13px/18px var(--ui);color:var(--t3);font-variant-numeric:tabular-nums;white-space:nowrap}
.wv-mk{flex:none;display:flex;margin-left:auto;padding-left:4px;color:var(--t1)}
.wv-time+.wv-mk{margin-left:0}
.wv-fold{display:flex;align-items:center;gap:8px;height:20px;margin-top:4px;margin-left:-24px;padding-left:24px;font:400 13px/18px var(--ui);color:var(--t2)}
.wv-fold .wv-chev{position:absolute;left:8px;color:var(--t3)}
.wv-cnt{display:inline-flex;align-items:center;gap:4px;font:400 12px/16px var(--mono);color:var(--t2)}
.wv-tree{position:absolute;left:15.5px;border-left:1px solid var(--b2);pointer-events:none}
.wv-bend{position:absolute;left:15.5px;width:7px;border-left:1px solid var(--b2);border-bottom:1px solid var(--b2);border-bottom-left-radius:8px;pointer-events:none}
.wv-card{position:absolute;top:6px;bottom:6px;border-radius:10px;background:var(--bg-app);box-shadow:var(--card-edge),0 1px 3px #00000059;overflow:hidden;display:flex;flex-direction:column}
.wv-hd{flex:none;position:relative;height:36px;display:flex;align-items:center;gap:12px;padding:0 8px 0 16px;z-index:2}
.wv-ttl{margin:0;font:500 16px/22px var(--ui);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-bra{display:inline-flex;align-items:center;gap:6px;font:400 12px/16px var(--mono);color:var(--t3);white-space:nowrap}
.wv-meta{font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap;padding:0 4px}
.wv-sp{flex:1;min-width:8px}
.wv-tools{display:flex;align-items:center;gap:8px}
.wv-panes{display:flex;gap:2px}
.wv-git{display:inline-flex;height:28px;border:1px solid var(--b2);border-radius:5px;margin-right:8px}
.wv-git>b{display:inline-flex;align-items:center;gap:6px;padding:0 2px 0 10px;font:500 13px/18px var(--ui);color:var(--t1);white-space:nowrap}
.wv-git>i{display:inline-flex;align-items:center;padding:0 6px 0 2px;color:var(--t2)}
.wv-git .wv-n{font:400 12px/16px var(--mono);color:var(--t2)}
.wv-toast{position:absolute;display:flex;align-items:center;gap:8px;height:36px;padding:0 6px 0 12px;border-radius:8px;background:#131317;box-shadow:var(--float-edge),0 16px 40px #00000080;font:400 13px/18px var(--ui);white-space:nowrap;z-index:5}
.wv-toast .wv-tt{color:var(--t1)}.wv-toast .wv-dt{color:var(--t2)}
.wv-btn{display:inline-flex;align-items:center;gap:8px;height:24px;padding:0 8px;border-radius:5px;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.wv-btn[data-fill]{background:var(--bg-selected);color:var(--t1)}
.wv-feed{position:relative;flex:1;min-height:0;overflow:hidden}
.wv-col{position:absolute;left:50%;top:0;width:720px;margin-left:-360px;display:flex;flex-direction:column;gap:12px;padding-top:24px}
.wv-col>.wv-turn{margin-top:12px}
.wv-user{display:flex;justify-content:flex-end}
.wv-bub{max-width:83%;padding:8px 12px;border-radius:15px;background:var(--bg-selected);font:400 14px/22px var(--ui)}
.wv-txt{margin:0;font:400 14px/22px var(--ui);color:var(--t1)}
.wv-txt code,.wv-bub code{font:400 12px/20px var(--mono);padding:1px 4px;border-radius:3px;background:var(--bg-selected)}
.wv-txt ul{margin:0;padding-left:22px}
.wv-step{display:flex;align-items:center;gap:8px;font:400 13px/20px var(--ui);color:var(--t3);min-width:0}
.wv-step>span{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-dsp{display:flex;flex-direction:column;gap:4px;font:400 13px/20px var(--ui)}
.wv-dh{display:flex;align-items:center;gap:8px;min-width:0}
.wv-dh b{font-weight:500;color:var(--t1);white-space:nowrap}
.wv-mono{font:400 12px/16px var(--mono);color:var(--t3);font-variant-numeric:tabular-nums}
.wv-graph{position:relative}
.wv-graph svg.wv-wires{position:absolute;inset:0;overflow:visible}
.wv-par{position:absolute;display:grid;place-items:center;width:36px;height:36px;border-radius:50%;background:#fff;color:#0d0d10}
.wv-plab{position:absolute;font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap}
.wv-kid{position:absolute;width:32px;height:32px}
.wv-kid>svg{position:absolute;inset:0}
.wv-kid>.wv-km{position:absolute;inset:0;display:grid;place-items:center;color:var(--t1)}
.wv-klab{position:absolute;display:flex;flex-direction:column;transform:translateY(-50%);white-space:nowrap}
.wv-klab .wv-k1{display:flex;gap:6px;align-items:baseline}
.wv-klab .wv-k3{color:var(--t2)}
.wv-klab .wv-k3[data-tone=attention]{color:var(--attention)}.wv-klab .wv-k3[data-tone=error]{color:var(--error)}
.wv-flow{animation:wv-flow 1s linear infinite}
@keyframes wv-flow{to{stroke-dashoffset:-18}}
.wv-spin{transform-origin:7px 7px;animation:wv-spin .9s linear infinite}
.wv-arc{transform-box:fill-box;transform-origin:center;animation:wv-spin 1.1s linear infinite}
@keyframes wv-spin{to{transform:rotate(360deg)}}
.wv-rep{display:flex;flex-direction:column;gap:2px;padding:10px 12px;border-radius:10px;box-shadow:inset 0 0 0 1px var(--b2);font:400 13px/20px var(--ui)}
.wv-rep .wv-r1{display:flex;align-items:center;gap:6px}
.wv-rep .wv-r1 b{font-weight:500}
.wv-rep .wv-dim{color:var(--t3)}.wv-rep .wv-sec{color:var(--t2)}
.wv-cmp{position:absolute;left:50%;bottom:12px;width:720px;margin-left:-360px;display:flex;flex-direction:column;gap:8px;z-index:3}
.wv-strip{display:flex;align-items:center;gap:6px;height:36px;padding:0 8px 0 12px;border-radius:10px;background:var(--bg-section);font:400 13px/20px var(--ui)}
.wv-strip b{font-weight:500}
.wv-ring{display:grid;place-items:center;width:22px;height:22px;border:1.5px solid var(--b3);border-radius:50%;background:var(--bg-app);color:var(--t1)}
.wv-ring+.wv-ring{margin-left:-6px}
.wv-ring[data-s=running]{border-color:var(--working);border-left-color:var(--b1)}
.wv-ring[data-s=need]{border-color:var(--attention)}.wv-ring[data-s=done]{border-color:var(--done)}.wv-ring[data-s=error]{border-color:var(--error)}
.wv-box{display:flex;flex-direction:column;gap:10px;padding:10px 8px 8px;border-radius:15px;background:var(--bg-section);box-shadow:inset 0 0 0 1px var(--b2),inset 0 1px 0 #ffffff1a,0 8px 24px -8px #00000080}
.wv-in{min-height:22px;padding:2px 8px 0;font:400 14px/22px var(--ui);color:var(--t1)}
.wv-in:empty::before,.wv-in[data-ph]::before{content:attr(data-ph);color:var(--t3)}
.wv-in[data-ph]:not(:empty)::before{content:none}
.wv-pk{display:flex;align-items:center;gap:2px}
.wv-pick{display:inline-flex;align-items:center;gap:4px;height:24px;padding:0 8px;border-radius:5px;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.wv-pick>span{color:var(--t1)}
.wv-send{display:grid;place-items:center;width:28px;height:28px;border-radius:50%;background:radial-gradient(circle at 50% 30%,#fff,#f3e9f2);box-shadow:inset 0 0 0 1px #ffd3e0,0 1px 3px #00000073;color:#0d0d10}
.wv-ctx{width:16px;height:16px;margin-right:6px;border-radius:50%;box-shadow:inset 0 0 0 1.5px var(--b3)}
.wv-bhd{gap:12px}
.wv-seg{display:inline-flex;padding:1px;border:1px solid var(--b2);border-radius:5px}
.wv-seg>span{display:grid;place-items:center;height:24px;padding:0 12px;border-radius:3px;font:500 13px/18px var(--ui);color:var(--t2)}
.wv-seg>span[data-on]{background:var(--bg-selected);color:var(--t1)}
.wv-sum{font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap}
.wv-filter{display:flex;align-items:center;gap:8px;width:220px;height:28px;padding:0 8px;border:1px solid var(--b2);border-radius:5px;color:var(--t3);font:400 13px/18px var(--ui);white-space:pre}
.wv-body{flex:1;min-height:0;display:flex;flex-direction:column;gap:16px;padding:4px 16px 16px;overflow:hidden}
.wv-cols{display:flex;gap:12px;flex:1 0 auto}
.wv-bcol{flex:1 1 0;min-width:0;display:flex;flex-direction:column;gap:8px}
.wv-bch{display:flex;align-items:center;gap:6px;height:40px;padding:0 16px 0 2px;border-bottom:1px solid var(--b1)}
.wv-bch b{font:600 14px/20px var(--ui);white-space:nowrap}
.wv-bch i{font:400 12px/20px var(--mono);font-style:normal;color:var(--t3)}
.wv-bc{--bg:#1a1a1f;--meta:#bebebe;display:flex;flex-direction:column;gap:2px;padding:10px 12px;border-radius:5px;background:var(--bg)}
.wv-bc[data-c=attention]{--bg:#371a27;--meta:#e9a8c3}.wv-bc[data-c=error]{--bg:#3a1b19;--meta:#f0a9a2}
.wv-bc[data-c=review]{--bg:#0e2c1a;--meta:#91cea6}.wv-bc[data-c=working]{--bg:#14263d;--meta:#99c1f4}
.wv-bc .wv-bh{display:flex;align-items:center;gap:8px;min-width:0}
.wv-bc .wv-bt{flex:1;min-width:0;font:500 14px/20px var(--ui);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-bc .wv-bm{flex:none;font:400 12px/20px var(--mono);color:var(--meta);white-space:nowrap}
.wv-bc .wv-bw{font:400 13px/18px var(--ui);color:var(--meta);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-bc .wv-bs{font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-bc .wv-bst{font:400 12px/18px var(--mono);color:var(--meta)}
.wv-bc .wv-bq{display:flex;gap:8px;margin-top:6px}
.wv-scope{display:flex;gap:20px;padding:0 8px}
.wv-scope>span{height:28px;padding-top:4px;border-bottom:1px solid transparent;font:400 14px/20px var(--ui);color:var(--t2)}
.wv-scope>span[data-on]{font-weight:500;color:var(--t1);border-bottom-color:var(--t1)}
.wv-repo{display:flex;flex-direction:column;gap:4px}
.wv-rh{display:flex;align-items:center;gap:8px;height:28px;padding:0 8px}
.wv-rh b{font:600 14px/20px var(--ui)}.wv-rh span{font:400 13px/18px var(--ui);color:var(--t3)}
.wv-ghc{display:flex;align-items:flex-start;gap:24px}
.wv-ghcol{flex:1 1 0;min-width:0;display:flex;flex-direction:column;gap:2px}
.wv-gh{display:flex;align-items:center;gap:6px;height:32px;padding:0 8px}
.wv-gh b{font:500 13px/18px var(--ui);color:var(--t2)}.wv-gh i{font:400 12px/16px var(--mono);font-style:normal;color:var(--t3)}
.wv-ghr{display:flex;align-items:center;gap:8px;height:36px;padding:0 8px;border-radius:5px}
.wv-ghr[data-on]{background:var(--bg-selected)}
.wv-ghr .wv-no{flex:none;font:400 12px/16px var(--mono);color:var(--t3)}
.wv-ghr .wv-gt{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-ghr .wv-tag{flex:none;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.wv-ghr .wv-tag[data-tone=quiet]{color:var(--t3)}.wv-ghr .wv-tag[data-tone=attention]{color:var(--attention)}.wv-ghr .wv-tag[data-tone=error]{color:var(--error)}
.wv-ghr .wv-tm{flex:none;width:36px;text-align:right;font:400 13px/18px var(--ui);color:var(--t3)}
.wv-link{flex:none;display:flex;align-items:center;gap:6px;max-width:55%;font:400 13px/18px var(--ui);color:var(--t1);white-space:nowrap;overflow:hidden}
.wv-link>span{overflow:hidden;text-overflow:ellipsis}
.wv-paneh{flex:none;display:flex;align-items:center;gap:8px;height:40px;padding:0 8px 0 16px}
.wv-paneh h3{margin:0;font:500 16px/22px var(--ui)}
.wv-paneh .wv-ctxt{font:400 12px/16px var(--mono);color:var(--t3)}
.wv-wl{display:flex;flex-direction:column;gap:2px;padding:2px 6px 0}
.wv-wi{border-radius:5px}
.wv-wi[data-open]{background:var(--bg-hover)}
.wv-wr{display:flex;align-items:center;gap:8px;min-width:0;padding:6px 12px 6px 8px}
.wv-wr .wv-wt{flex:0 1 auto;min-width:0;max-width:60%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.wv-wr .wv-ww{flex:1 1 0;display:inline-flex;align-items:center;gap:4px;min-width:0;font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap;overflow:hidden}
.wv-wr .wv-wa{flex:none;width:6ch;text-align:right;font:400 12px/16px var(--mono);color:var(--t3)}
.wv-wr .wv-wd{flex:none;width:11ch;text-align:right;font:400 12px/16px var(--mono);color:var(--t3)}
.wv-wr .wv-wrad{flex:none;display:inline-flex;justify-content:flex-start;min-width:44px}
.wv-tagr{display:inline-flex;align-items:center;gap:4px;font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.wv-tagr[data-tone=conflict] svg{color:var(--error)}.wv-tagr[data-tone=behind] svg{color:var(--t2)}
.wv-wdet{display:flex;flex-direction:column;gap:4px;padding:2px 8px 8px 30px}
.wv-wdet p{display:flex;gap:12px;margin:0;font:400 13px/18px var(--ui);color:var(--t2)}
.wv-wdet p i{font:400 12px/18px var(--mono);font-style:normal;color:var(--t3)}
.wv-wact{display:flex;align-items:center;gap:8px;padding-top:4px}
.wv-tile{position:absolute;display:flex;flex-direction:column;overflow:hidden;border:1px solid var(--b2);border-radius:10px;background:var(--bg-sidebar);box-shadow:0 24px 60px -20px #000c}
.wv-bar{flex:none;height:48px;display:flex;align-items:center;gap:10px;padding:0 10px 0 16px;background:var(--bg-app)}
.wv-bar .wv-tt{font:600 14px/20px var(--ui);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;flex:0 0 auto;max-width:45%}
.wv-bar .wv-pth{font:400 13px/18px var(--ui);color:var(--t3);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;flex-shrink:2;min-width:0}
.wv-bar .wv-st{font:400 13px/18px var(--ui);color:var(--t2);white-space:nowrap}
.wv-vr{width:1px;height:16px;background:var(--b2)}
.wv-term{flex:1;min-height:0;padding:12px 16px;background:var(--bg-app);font:400 13px/20px var(--mono);color:var(--term);white-space:pre;overflow:hidden}
.wv-term .g{color:#3dd68c;width:auto;height:auto;border:0;border-radius:0;display:inline;background:none;box-shadow:none;animation:none;-webkit-mask:none;mask:none;position:static}.wv-term .c{color:#4ccce6}.wv-term .y{color:#f2c230}.wv-term .r{color:#ff5c5c}.wv-term .b{color:#5ea1ff}.wv-term .p{color:#ff5fb0}.wv-term .d{color:var(--t3)}.wv-term .s{color:var(--t2)}.wv-term .w{color:#fff;font-weight:500}
.wv-term .cur{display:inline-block;width:8px;height:16px;vertical-align:-3px;background:var(--term)}
@media (prefers-reduced-motion:reduce){.wv-flow,.wv-spin,.wv-arc{animation:none}}
`
if (!document.getElementById('wv-shell')) { const s = document.createElement('style'); s.id = 'wv-shell'; s.textContent = CSS; document.head.appendChild(s) }

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c])
const node = (html) => { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstElementChild }
const put = (parent, html) => { const el = typeof html === 'string' ? node(html) : html; parent.appendChild(el); return el }

/** A Phosphor glyph (256 view box) in currentColor. */
const icon = (name, s = 16, cls = '') => `<svg class="${cls}" width="${s}" height="${s}" viewBox="0 0 256 256" fill="currentColor" aria-hidden="true">${(ICONS[name] || []).map((d) => `<path d="${d}"/>`).join('')}</svg>`

/** ui/StatusGlyph.tsx, 14 px. Accepts the app's names and the site's short ones. */
const ST = { need: 'needs_you', needs: 'needs_you', attention: 'needs_you', done: 'done_unread', review: 'done_unread', working: 'running', err: 'error' }
const status = (s) => ST[s] || s
const glyph = (s) => {
  s = status(s)
  const body = {
    running: `<g class="wv-spin"><path d="M7 2.5A4.5 4.5 0 1 1 2.5 7" stroke="var(--working)" stroke-width="1.75" stroke-linecap="round"/></g>`,
    needs_you: `<circle cx="7" cy="7" r="7" fill="var(--attention-bg)"/><circle cx="7" cy="7" r="4" fill="var(--attention)"/>`,
    done_unread: `<path d="M3.2 7.3 5.9 10l4.9-5.6" stroke="var(--done)" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/>`,
    error: `<g stroke="var(--error)" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M7 2.1 12.3 11.4H1.7Z"/><path d="M7 5.6V8"/><circle cx="7" cy="9.75" r=".7" fill="var(--error)" stroke="none"/></g>`,
    idle: `<circle cx="7" cy="7" r="3.25" stroke="var(--idle)" stroke-width="1.5"/>`,
    exited: `<path d="M4.25 7h5.5" stroke="var(--t4)" stroke-width="1.5" stroke-linecap="round"/>`,
    queued: `<circle cx="7" cy="7" r="4.25" stroke="var(--t2)" stroke-width="1.5"/>`
  }[s] || ''
  return `<svg class="wv-g" data-s="${s}" width="14" height="14" viewBox="0 0 14 14" fill="none">${body}</svg>`
}
const WORD = { running: 'Running', needs_you: 'Needs you', done_unread: 'Done', idle: 'Idle', error: 'Error', exited: 'Exited' }

/** An agent's mark as the app draws it: monochrome, currentColor (marks.js holds the 24-box paths). */
const LETTER = { droid: 'D', crush: 'C', auggie: 'A' }
const AGENT_NAME = { claude: 'Claude Code', codex: 'Codex', gemini: 'Gemini CLI', opencode: 'OpenCode', qwen: 'Qwen Code', pi: 'Pi', copilot: 'Copilot CLI', cursor: 'Cursor Agent', grok: 'Grok', kimi: 'Kimi Code', droid: 'Droid', amp: 'Amp', kiro: 'Kiro', crush: 'Crush', goose: 'Goose', cline: 'Cline', antigravity: 'Antigravity', auggie: 'Auggie', codebuddy: 'CodeBuddy', terminal: 'Terminal' }
const mark = (agent, s = 16) => {
  if (agent === 'terminal') return icon('Terminal', s)
  const M = MARK
  if (M[agent]) return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">${M[agent].map((d) => `<path fill-rule="evenodd" d="${d}"/>`).join('')}</svg>`
  return `<b style="display:grid;place-items:center;width:${s}px;height:${s}px;font:700 ${Math.round(s * .8)}px/1 var(--ui)">${LETTER[agent] || '›'}</b>`
}

/* ---------- window ---------- */
/** The base layer, traffic lights, the sidebar on the base and the cards cut out of it (6 px gaps, radius 10). */
function window_(parent, { x = 0, y = 0, w = 1280, h = 768, sidebar = true, right = 0, lights = true } = {}) {
  const el = put(parent, `<div class="wv-win" style="left:${x}px;top:${y}px;width:${w}px;height:${h}px"></div>`)
  if (lights) put(el, `<div class="wv-lights"><i></i><i></i><i></i></div>`)
  const side = sidebar ? put(el, `<div class="wv-side"></div>`) : null
  const left = sidebar ? 264 : 6
  const main = put(el, `<div class="wv-card" style="left:${left}px;right:${right ? right + 12 : 6}px"></div>`)
  const rightCard = right ? put(el, `<div class="wv-card" style="right:6px;width:${right}px"></div>`) : null
  return { el, side, main, right: rightCard }
}

/* ---------- sidebar ---------- */
const navItem = (ic, label, { on = false, badge = '' } = {}) => `<div class="wv-ni"${on ? ' data-on' : ''}>${icon(ic)}<span>${esc(label)}</span>${badge ? `<em>${badge}</em>` : ''}</div>`
/** One session row (sidebar/SessionRow.tsx): glyph · title · time / branch · agent mark, optional members fold line. */
function row(s) {
  const st = status(s.status || 'idle')
  const members = s.members ? `<div class="wv-l wv-fold">${icon('ChevronRight', 16, 'wv-chev')}<span>${s.members.n === 1 ? '1 member' : `${s.members.n} members`}</span>${(s.members.counts || []).map(([g, n]) => `<span class="wv-cnt">${glyph(g)}${n}</span>`).join('')}</div>` : ''
  return `<div class="wv-row${s.selected ? ' sel' : ''}" data-s="${st}"${st === 'needs_you' ? ' data-att' : ''}${s.depth ? ` data-depth="${s.depth}"` : ''}${s.id ? ` data-id="${esc(s.id)}"` : ''}>
    <div class="wv-l"><span class="wv-gl">${glyph(st)}</span><span class="wv-tt">${esc(s.title)}</span>${s.time ? `<span class="wv-time">${esc(s.time)}</span>` : ''}</div>
    <div class="wv-l"><span class="wv-br">${esc(s.branch || '')}</span>${s.agent ? `<span class="wv-mk">${mark(s.agent)}</span>` : ''}</div>${members}</div>`
}
/** sidebar(side, {projects:[{name, colour 1–8, sessions:[…]}], nav, footer, board}) → {el, rows: Map(title → row)} */
function sidebar(side, { projects = [], nav = true, footer = true, board = false, boardBadge = '' } = {}) {
  side.innerHTML = ''
  put(side, `<div class="wv-sbar"><span class="wv-ib">${icon('ListTree')}</span><span class="wv-ib">${icon('PanelLeft')}</span></div>`)
  if (nav) put(side, `<div class="wv-nav">${navItem('Folder', 'Project')}${navItem('Search', 'Jump to…')}${navItem('LayoutList', 'Board', { on: board, badge: boardBadge })}${navItem('Clock', 'Schedule')}</div>`)
  const list = put(side, `<div class="wv-sess"></div>`)
  const PC = ['#8b8dff', '#f2c230', '#3dd6c3', '#ff8a57', '#b98af0', '#4ccce6', '#9ad14b', '#d0a57f']
  const rows = new Map()
  for (const p of projects) {
    const g = put(list, `<div class="wv-grp"><div class="wv-ph"><span style="color:${PC[((p.colour || 1) - 1) % 8]}">${icon('Folder')}</span>${esc(p.name)}</div></div>`)
    for (const s of p.sessions || []) { const r = put(g, row(s)); rows.set(s.id || s.title, r) }
    treeLines(g)
  }
  if (footer) put(side, `<div class="wv-foot">${navItem('Gauge', 'Usage')}${navItem('Sliders', 'Settings')}</div>`)
  return { el: side, list, rows }
}
/** The dispatcher → child hairlines (SessionRow.module.css data-tree), drawn after layout. */
function treeLines(g) {
  requestAnimationFrame(() => {
    const rs = [...g.querySelectorAll('.wv-row')]
    rs.forEach((r, i) => {
      if (r.dataset.depth !== '1') return
      const kids = []; let j = i; while (j < rs.length && rs[j].dataset.depth === '1') kids.push(rs[j++])
      if (kids[0] !== r) return
      const par = rs[i - 1]; if (!par) return
      const top = par.offsetTop + 6 + 18 + 4, last = kids[kids.length - 1]
      const bend = last.offsetTop + 6 + 10
      g.insertAdjacentHTML('beforeend', `<i class="wv-tree" style="top:${top}px;height:${bend - top - 8}px"></i>`)
      kids.forEach((k) => g.insertAdjacentHTML('beforeend', `<i class="wv-bend" style="top:${k.offsetTop + 6 + 10 - 8}px;height:9px"></i>`))
    })
  })
}

/* ---------- header ---------- */
/** The git button (session-header/GitButton.tsx): label · count · chevron. */
const gitButton = (label = 'Commit', { count = '' } = {}) => `<span class="wv-git"><b class="wv-gm">${esc(label)}${count ? `<span class="wv-n">${esc(count)}</span>` : ''}</b><i>${icon('ChevronDown', 14)}</i></span>`
/** header(card, {title, branch, git, panel:'browser'|'git'|'worktree'|'files', extra, tools}) → {el, git, title} */
function header(card, { title = '', branch = 'main', git = 'Commit', gitCount = '', panel = null, extra = '', tools = true, close = false } = {}) {
  const P = [['browser', 'Globe'], ['git', 'GitBranch'], ['worktree', 'GitFork'], ['files', 'Folder']]
  const el = put(card, `<header class="wv-hd"><h3 class="wv-ttl">${esc(title)}</h3>${branch ? `<span class="wv-bra">${icon('GitBranch', 14)}${esc(branch)}</span>` : ''}${extra}<span class="wv-sp"></span>
    ${git ? gitButton(git, { count: gitCount }) : ''}${tools ? `<span class="wv-tools"><span class="wv-ib">${icon('Paperclip')}</span><span class="wv-panes">${P.map(([v, k]) => `<span class="wv-ib" data-panel="${v}"${panel === v ? ' data-on' : ''}>${icon(k)}</span>`).join('')}</span><span class="wv-ib">${icon('Ellipsis')}</span>${close ? `<span class="wv-ib">${icon('X')}</span>` : ''}</span>` : ''}</header>`)
  return { el, git: el.querySelector('.wv-git'), gitLabel: el.querySelector('.wv-gm'), title: el.querySelector('.wv-ttl') }
}
/** The result line under the git button (GitButton.module.css .toast): ✓ Created PR #n · title · Undo. */
function prToast(parent, { n = 7, title = '', x = 0, y = 0, text = null, undo = true } = {}) {
  return put(parent, `<div class="wv-toast" style="left:${x}px;top:${y}px"><span style="color:var(--done)">${icon('Check', 14)}</span><span class="wv-tt">${esc(text || `Created PR #${n}`)}</span>${title ? `<span class="wv-dt">${esc(title)}</span>` : ''}${undo ? `<span class="wv-btn" data-fill>${icon('Undo', 14)}Undo</span>` : ''}</div>`)
}

/* ---------- chat (GUI session) ---------- */
/** feed(card) → the 720 column inside the card, under the header. */
function feed(card) { const f = put(card, `<div class="wv-feed"></div>`); const col = put(f, `<div class="wv-col"></div>`); return { el: f, col } }
const user = (col, text, { turn = true } = {}) => put(col, `<div class="wv-user${turn ? ' wv-turn' : ''}"><div class="wv-bub">${text}</div></div>`)
const text = (col, html) => put(col, `<p class="wv-txt">${html}</p>`)
const step = (col, { ic = 'Wrench', text: t = '' } = {}) => put(col, `<div class="wv-step">${icon(ic, 16)}<span>${t}</span></div>`)
/**
 * The dispatch block (gui/Dispatch.tsx, running state as in e2e gui-dispatch/running): head line, the graph (the
 * dispatcher's white disc, a wire per child, each child's ring with its mark, title · agent / time / state word).
 * kids: [{title, agent, time, state:'running'|'needs_you'|'done'|'error'|'pending', word?}]
 */
function dispatch(col, { lead = 'claude', kids = [], timer = '0:02' } = {}) {
  const PITCH = 64, n = Math.max(kids.length, 1), PY = (n * PITCH) / 2 - 1, H = PY + ((n - 1) / 2) * PITCH + 30
  const el = put(col, `<div class="wv-dsp"><div class="wv-dh">${icon('Split', 16)}<b>${kids.length === 1 ? 'Dispatched 1 session' : `Dispatched ${kids.length} sessions`}</b><span class="wv-sp"></span><span class="wv-counts" style="display:inline-flex;gap:8px;align-items:center"></span><span class="wv-mono wv-timer">${esc(timer)}</span></div>
    <div class="wv-graph" style="height:${H}px"><svg class="wv-wires" width="720" height="${H}" viewBox="0 0 720 ${H}" fill="none"></svg>
      <div class="wv-par" style="left:4px;top:${PY - 18}px">${mark(lead, 18)}</div><div class="wv-plab" style="left:0;top:${PY + 22}px">Dispatcher</div></div></div>`)
  const graph = el.querySelector('.wv-graph'), wires = el.querySelector('.wv-wires')
  const py = PY, KX = 236
  const kidEls = kids.map((k, i) => {
    const ky = PY + (i - (kids.length - 1) / 2) * PITCH
    const d = `M40 ${py} C 130 ${py}, 130 ${ky}, ${KX - 16} ${ky}`
    wires.insertAdjacentHTML('beforeend', `<g data-k="${i}"><path class="wv-wire" d="${d}" stroke="var(--b1)" stroke-width="1.5" stroke-linecap="round"/><path class="wv-fl wv-flow" d="${d}" stroke="var(--working)" stroke-width="1.5" stroke-linecap="round" stroke-dasharray="2 7"/></g>`)
    const ring = put(graph, `<div class="wv-kid" style="left:${KX - 16}px;top:${ky - 16}px"><svg width="32" height="32" viewBox="0 0 32 32" fill="none"><circle class="wv-node" cx="16" cy="16" r="15" fill="var(--bg-app)" stroke="var(--b1)" stroke-width="1.5"/><circle class="wv-arc" cx="16" cy="16" r="15" stroke="var(--working)" stroke-width="1.5" stroke-linecap="round" stroke-dasharray="70 30"/></svg><span class="wv-km">${mark(k.agent, 16)}</span></div>`)
    const lab = put(graph, `<div class="wv-klab" style="left:${KX + 26}px;top:${ky}px"><span class="wv-k1"><span class="wv-kt">${esc(k.title)}</span><span style="color:var(--t3)">${esc(AGENT_NAME[k.agent] || k.agent)}</span></span><span class="wv-mono wv-kti">${esc(k.time || '0:02')}</span><span class="wv-k3">Running</span></div>`)
    const api = { ring, lab, wire: wires.querySelector(`g[data-k="${i}"]`), set: (s) => setKid(api, s) }
    api.set(k.state || 'running')
    return api
  })
  const counts = el.querySelector('.wv-counts')
  const recount = () => { const n = kidEls.filter((k) => k.state === 'running').length; counts.innerHTML = n ? `<span class="wv-cnt">${glyph('running')}${n}</span>` : `<span class="wv-cnt" style="color:var(--done)">${icon('Check', 14)}${kidEls.length}</span>` }
  kidEls.forEach((k) => { const s = k.set; k.set = (st) => { s(st); recount() } })
  recount()
  return { el, kids: kidEls, timer: el.querySelector('.wv-timer') }
}
function setKid(k, s) {
  s = status(s); k.state = s
  const node = k.ring.querySelector('.wv-node'), arc = k.ring.querySelector('.wv-arc')
  const wire = k.wire.querySelector('.wv-wire'), fl = k.wire.querySelector('.wv-fl')
  const tone = { running: 'var(--b1)', needs_you: 'var(--attention)', error: 'var(--error)', done_unread: 'var(--done)', pending: 'var(--b2)' }[s] || 'var(--b3)'
  node.setAttribute('stroke', tone); arc.style.display = s === 'running' ? '' : 'none'; fl.style.display = s === 'running' ? '' : 'none'
  wire.setAttribute('stroke', s === 'running' ? 'var(--b1)' : s === 'needs_you' ? 'var(--attention)' : s === 'error' ? 'var(--error)' : 'var(--b3)')
  wire.setAttribute('stroke-dasharray', s === 'pending' ? '3 4' : '')
  const w = k.lab.querySelector('.wv-k3')
  w.textContent = { running: 'Running', needs_you: 'Needs you', done_unread: 'Done', error: 'Error', pending: 'Waiting for Start', exited: 'Exited' }[s] || s
  w.dataset.tone = s === 'needs_you' ? 'attention' : s === 'error' ? 'error' : ''
}
/** A child's report in the chat (Dispatch.tsx reportCard): agent · Report · title ✓ sent a report / branch / summary / Open session ›. */
function report(col, { agent = 'cursor', title = '', branch = '', changes = '', summary = '', time = '' } = {}) {
  return put(col, `<div class="wv-rep"><div class="wv-r1">${mark(agent, 14)}<b>${esc(AGENT_NAME[agent] || agent)}</b><span class="wv-dim">Report</span><span>${esc(title)}</span><span style="color:var(--done);display:inline-flex">${icon('Check', 14)}</span><span class="wv-dim">sent a report</span><span class="wv-sp"></span><span class="wv-mono">${esc(time)}</span></div>
    ${branch ? `<div class="wv-dim"><span class="wv-mono" style="color:var(--t2)">${esc(branch)}</span>${changes ? ` · ${changes}` : ''}</div>` : ''}<div class="wv-sec">${esc(summary)}</div><div class="wv-sec" style="display:flex;align-items:center;gap:4px">Open session${icon('ChevronRight', 12)}</div></div>`)
}
/** The composer (gui/Composer.tsx) with the dispatch strip above it when `strip` is given. */
function composer(card, { placeholder = 'Reply', value = '', model = 'Opus', agent = 'claude', effort = 'Max', permission = 'Ask', strip = null } = {}) {
  const el = put(card, `<div class="wv-cmp">${strip ? stripHtml(strip) : ''}<div class="wv-box"><div class="wv-in" data-ph="${esc(placeholder)}">${esc(value)}</div>
    <div class="wv-pk"><span class="wv-ib" style="width:28px;height:24px">${icon('Plus', 16)}</span><span class="wv-pick">${mark(agent, 14)}<span>${esc(model)}</span>${icon('ChevronDown', 12)}</span><span class="wv-pick">${icon('Brain', 14)}<span>${esc(effort)}</span>${icon('ChevronDown', 12)}</span><span class="wv-pick">${icon('Shield', 14)}<span>${esc(permission)}</span>${icon('ChevronDown', 12)}</span><span class="wv-sp"></span><span class="wv-ctx"></span><span class="wv-send">${icon('ArrowUp', 14)}</span></div></div></div>`)
  return { el, input: el.querySelector('.wv-in'), send: el.querySelector('.wv-send'), strip: el.querySelector('.wv-strip') }
}
const stripHtml = ({ kids = [], label = null } = {}) => {
  const run = kids.filter((k) => status(k.state) === 'running').length
  return `<div class="wv-strip"><span style="display:inline-flex">${kids.map((k) => `<span class="wv-ring" data-s="${k.state === 'done' || status(k.state) === 'done_unread' ? 'done' : k.state === 'need' || status(k.state) === 'needs_you' ? 'need' : status(k.state)}">${mark(k.agent, 12)}</span>`).join('')}</span><b>${esc(label || (kids.length === 1 ? 'Dispatched 1 session' : `Dispatched ${kids.length} sessions`))}</b>${run ? `<span class="wv-cnt">${glyph('running')}${run}</span>` : ''}<span class="wv-sp"></span><span style="color:var(--t3);display:grid;place-items:center;width:24px">${icon('ChevronRight', 16)}</span></div>`
}

/* ---------- terminal ---------- */
/** Mono pane content; lines are HTML with spans .g .c .y .r .b .p .d .s .w (colours) and .cur (cursor). */
function terminal(parent, { lines = [], pad = '12px 16px' } = {}) {
  return put(parent, `<div class="wv-term" style="padding:${pad}">${lines.join('\n')}</div>`)
}
/** A board-overlay tile (overview/SessionOverlay): 48-high bar with glyph, title, path, state · time, Enter session, ×. */
function tile(parent, { x = 0, y = 0, w = 600, h = 400, status: st = 'running', title = '', path = '', state = null, sideBySide = false, lines = [] } = {}) {
  const s = status(st)
  const el = put(parent, `<div class="wv-tile" style="left:${x}px;top:${y}px;width:${w}px;height:${h}px"><div class="wv-bar">${glyph(s)}<span class="wv-tt">${esc(title)}</span><span class="wv-pth">${esc(path)}</span><span class="wv-sp"></span><span class="wv-st">${esc(state || WORD[s] || '')}</span><span class="wv-vr"></span><span class="wv-btn">Enter session</span>${sideBySide ? `<span class="wv-btn">${icon('Columns', 14)}Side by side</span>` : ''}<span class="wv-ib">${icon('X')}</span></div></div>`)
  const term = terminal(el, { lines })
  return { el, bar: el.querySelector('.wv-bar'), term }
}

/* ---------- board ---------- */
const CARD = { needs_you: 'attention', error: 'error', done_unread: 'review', running: 'working', idle: 'idle', exited: 'idle' }
/** The Board header row (overview/Overview.tsx): Board · Progress | Tasks | GitHub · summary · (refresh) · filter. */
function boardHeader(card, { tab = 'Progress', summary = '', filter = null } = {}) {
  const ph = filter || (tab === 'GitHub' ? 'Filter  #number  label' : 'Filter  p:project  s:status')
  return put(card, `<header class="wv-hd wv-bhd" style="padding-right:12px"><h3 class="wv-ttl">Board</h3><span class="wv-seg">${['Progress', 'Tasks', 'GitHub'].map((t) => `<span${t === tab ? ' data-on' : ''}>${t}</span>`).join('')}</span><span class="wv-sum">${esc(summary)}</span><span class="wv-sp"></span>${tab === 'GitHub' ? `<span class="wv-ib">${icon('Refresh')}</span>` : ''}<span class="wv-filter">${icon('Search', 14)}${esc(ph)}</span></header>`)
}
/** A status card (Overview.module.css .card): glyph · title · time / where / what it is doing / +N −M. */
function boardCard(c) {
  const s = status(c.status)
  return `<div class="wv-bc" data-c="${CARD[s] || 'idle'}"${c.id ? ` data-id="${esc(c.id)}"` : ''}><div class="wv-bh">${glyph(s)}<span class="wv-bt">${esc(c.title)}</span><span class="wv-bm">${esc(c.time || '')}</span></div>${c.where ? `<div class="wv-bw">${esc(c.where)}</div>` : ''}${c.summary ? `<div class="wv-bs">${esc(c.summary)}</div>` : ''}${c.add != null ? `<div class="wv-bst">+${c.add} -${c.del || 0}</div>` : ''}${c.extra || ''}</div>`
}
/** board(card, {summary, cards:[{status,…}]}) groups cards into the five columns (Needs you · Error · To review · Running · Idle). */
function board(card, { summary = '', cards = [] } = {}) {
  const hd = boardHeader(card, { tab: 'Progress', summary })
  const body = put(card, `<div class="wv-body"><div class="wv-cols"></div></div>`)
  const COLS = [['needs_you', 'Needs you'], ['error', 'Error'], ['done_unread', 'To review'], ['running', 'Running'], ['idle', 'Idle']]
  const cols = {}
  for (const [k, label] of COLS) {
    const mine = cards.filter((c) => (status(c.status) === 'exited' ? 'idle' : status(c.status)) === k)
    cols[k] = put(body.firstElementChild, `<div class="wv-bcol" data-col="${k}"><div class="wv-bch"><b>${label}</b><i>${mine.length}</i></div>${mine.map(boardCard).join('')}</div>`)
  }
  return { header: hd, body, cols, card: (html) => node(boardCard(html)) }
}

/* ---------- GitHub tab ---------- */
/**
 * github(card, {summary, scope, repos:[{name, slug, issues:[{n,title,tag?,tone?,time?,link?:{status,word,title}|'queued'}], prs:[…]}]})
 * As overview/GitHubBoard: scope tabs, a repo header, Issue / PR columns, rows of icon · #n · title · tags · time.
 */
function github(card, { summary = '', scope = 'All', repos = [] } = {}) {
  const hd = boardHeader(card, { tab: 'GitHub', summary })
  const body = put(card, `<div class="wv-body" style="gap:24px"><div class="wv-scope">${['All', 'Assigned to me', 'Created by me', 'Review requested'].map((t) => `<span${t === scope ? ' data-on' : ''}>${t}</span>`).join('')}</div></div>`)
  const rows = new Map()
  for (const r of repos) {
    const g = put(body, `<div class="wv-repo"><div class="wv-rh"><span style="color:var(--t3);display:flex">${icon('ChevronDown', 16)}</span><b>${esc(r.name)}</b><span>${esc(r.slug || '')}</span></div><div class="wv-ghc"></div></div>`)
    const cols = g.querySelector('.wv-ghc')
    for (const [kind, items] of [['Issue', r.issues || []], ['PR', r.prs || []]]) {
      const c = put(cols, `<div class="wv-ghcol"><div class="wv-gh"><b>${kind}</b><i>${items.length}</i></div></div>`)
      for (const it of items) { const el = put(c, ghRow(it, kind)); rows.set(`${kind}#${it.n}`, el) }
    }
  }
  return { header: hd, body, rows, row: (it, kind = 'Issue') => node(ghRow(it, kind)) }
}
const ghLink = (l) => l === 'queued' ? `<span class="wv-link">${glyph('queued')}<span>Queued</span></span>` : `<span class="wv-link">${glyph(l.status)}<span>${esc(l.word || WORD[status(l.status)] || '')} · ${esc(l.title || '')}</span></span>`
function ghRow(it, kind = 'Issue') {
  const ic = kind === 'PR' ? icon('GitPR', 16) : icon('Record', 16)
  return `<div class="wv-ghr" data-n="${it.n}"><span style="display:flex">${ic}</span><span class="wv-no">#${it.n}</span><span class="wv-gt">${esc(it.title)}</span>${it.link ? ghLink(it.link) : `${it.tag ? `<span class="wv-tag" data-tone="${it.tone || 'quiet'}">${esc(it.tag)}</span>` : ''}<span class="wv-tm">${esc(it.time || '')}</span>`}</div>`
}

/* ---------- right panel: Worktree ---------- */
/** A right-panel card: the session header's tool row continues over its top, then PaneHeader (40) · title · context · actions. */
function paneHeader(card, { title = 'Worktree', context = '', actions = ['Plus'] } = {}) {
  return put(card, `<div class="wv-paneh"><h3>${esc(title)}</h3><span class="wv-ctxt">${esc(context)}</span><span class="wv-sp"></span>${actions.map((a) => `<span class="wv-ib">${icon(a)}</span>`).join('')}<span class="wv-ib">${icon('X')}</span></div>`)
}
const radarTag = (tone) => `<span class="wv-tagr" data-tone="${tone}">${icon(tone === 'conflict' ? 'Octagon' : 'ArrowDown', 14)}${tone === 'conflict' ? 'Conflict' : 'Behind'}</span>`
/**
 * worktrees(card, {project, rows:[{main:true, name} | {title, agent, branch, status, ahead, diff, tag:'conflict'|'behind',
 * open:{lines:[[text, mono?]], actions:['Merge into main…','Open folder','Let agent rebase']}}]})
 */
function worktrees(card, { project = '', rows = [] } = {}) {
  const ph = paneHeader(card, { title: 'Worktree', context: project })
  const list = put(card, `<div class="wv-wl"></div>`)
  const els = rows.map((r) => put(list, wtRow(r)))
  return { header: ph, list, rows: els, row: (r) => node(wtRow(r)) }
}
function wtRow(r) {
  if (r.main) return `<div class="wv-wi"><div class="wv-wr"><span style="width:14px;display:grid;place-items:center;color:var(--t3)">${icon('Minus', 12)}</span><span class="wv-wt">${esc(r.name || 'main')}</span><span class="wv-ww">main folder</span></div></div>`
  const det = r.open ? `<div class="wv-wdet">${(r.open.lines || []).map(([t, m]) => `<p><span>${esc(t)}</span>${m ? `<i>${esc(m)}</i>` : ''}</p>`).join('')}<div class="wv-wact">${(r.open.actions || []).map((a) => `<span class="wv-btn" data-fill>${esc(a)}</span>`).join('')}<span class="wv-sp"></span><span class="wv-btn" style="padding:0 4px">${icon('Ellipsis')}</span></div></div>` : ''
  return `<div class="wv-wi"${r.open ? ' data-open' : ''} data-title="${esc(r.title)}"><div class="wv-wr">${glyph(r.status || 'idle')}<span class="wv-wt">${esc(r.title)}</span><span class="wv-ww">${r.agent ? mark(r.agent, 14) : ''}${esc(r.branch || '')}</span>${r.diff ? `<span class="wv-wd">${r.diff}</span>` : ''}<span class="wv-wa">${esc(r.ahead || '')}</span><span class="wv-wrad">${r.tag ? radarTag(r.tag) : ''}</span></div>${det}</div>`
}

export const wv = { icon, glyph, mark, status, WORD, AGENT_NAME, esc, node, put, window: window_, sidebar, row, header, gitButton, prToast, feed, user, text, step, dispatch, report, composer, terminal, tile, boardHeader, boardCard, board, github, ghRow, paneHeader, worktrees, wtRow, radarTag }
