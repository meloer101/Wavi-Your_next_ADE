# Wavi 路线图与进度

> 最后更新：2026-12-10
> 本文只记**做到哪了**：已完成什么、正在做什么、还没做什么。产品最终长什么样写在 [PRD](PRD.md)。
> 维护规则：完成、新增、取消一项时直接改这里（勾选、移动或划掉），更新顶部日期；不要另建任务单、验收记录或计划文档。验收结论写进对应里程碑下面，几行即可。

标记：`[x]` 已完成 · `[ ]` 未完成 · ~~划线~~ 已取消（原因写在后面）。编号 F1–F20 见 PRD §4；A / B / D 是第二阶段的条目编号。

## 当前位置

- 2026-12-09：定下桌面端整体改写为原生 Swift、Electron 版冻结（只修 bug），见下方「进行中：原生重写」和 PRD §6.21 v1.313。其余「进行中」条目在 Electron 版上暂停，原生版追平后在原生版继续。
- 2026-12-08：发布 v0.26.0（worktree 标签页和卡片上方的会话头、agent 操作内置浏览器和「标注」、DeepSeek Harness、Git 图谱和 Worktree 悬停卡、Hugeicons 线条图标、黑白 agent 标志，PRD v1.289–v1.312）。
- [x] 2026-12-08：任务看板打开一张有会话的卡时出进度页的会话浮层（PRD v1.312）：`tasks/TaskBoard.tsx` 的 `openCard`；没有会话的卡和 ⌘E 仍是详情。
- [x] 2026-12-08：Git 图谱提交卡的正文整段显示、6 行高、在卡内滚动（PRD v1.311）：`panels/git/GitHoverCard.module.css` 的 `.body`，`e2e/git-panel.spec.ts` 的长正文断言。
- [x] 2026-12-08：Git 图谱的悬停卡（PRD v1.310，Figma 134A / 134A′ / 134B / 134B₂）：一行出提交卡（`panels/git/CommitHoverCard.tsx`，数据来自主进程 `git-graph.ts` 的 `commitDetail`，`log.ts` 的 `parseCommitDetail` 解析，合写的 agent 由 `graph-model.ts` 的 `agentOfCoAuthor` 对照全部 agent 认出）；本地分支胶囊出分支卡（`BranchHoverCard.tsx`，`branchDetail` 的基线复用 `git-worktrees.ts` 的 `branchBase`）；worktree 胶囊、或检出在 worktree 里的本地分支胶囊出 Worktree 视图那张卡（`GraphCard.tsx`）；去掉行、worktree 和本地分支胶囊上的 `title`。已验证：typecheck、lint、lint:deps、lint:dead、相关 vitest、`e2e/git-panel.spec.ts`。
- [x] 2026-12-08：会话头的 context 和额度合成一个标签，点开看 context 和各厂商额度（PRD v1.309）：`session-meta/MetaChips.tsx`（`MetersChip` 取代 `ContextChip`）、`session-header/SessionHeader.module.css` 的变窄规则；`e2e/session-meta.spec.ts`、`limit-resume.spec.ts`、`gui-session.spec.ts` 跟着改。
- [x] 2026-12-08：会话头和卡片之间的间距 8 → 6（PRD v1.308）：`--pane-header-height` / `PANE_HEADER_HEIGHT` 44 → 42，会话头和分屏选会话条顶上留 2，中线仍在 22；`e2e/worktree-tabs` / `right-panel` / `gui-session` 的 44 跟着改。
- [x] 2026-12-08：代码按语言上色（PRD v1.307）：文件视图的只读预览用 `gui/highlight.ts` 上色（`panels/files/preview-model.ts` 整个文件高亮再按行拆，上限 200 000 字符），函数和类型分色、最内层 scope 决定颜色，GUI 对话的代码块 / diff / 文件卡片同一套颜色（`gui/Chat.module.css`）。已验证：typecheck、lint、`src/renderer/gui` 和 `src/renderer/panels/files` 的 vitest、`e2e/right-panel.spec.ts`（新增用例比对五类颜色互不相同，深浅色截图 `13f-code-colors`）。
- [x] 2026-12-08：侧栏选中的会话和会话头的当前标签改成凸起的玻璃块（PRD v1.306，Figma 135B）：`styles/tokens.css` 新增 `--selected-raised-bg` / `--selected-raised-finish`（深浅各一组），`sidebar/SelectionDrop.module.css`、`session-header/Tabs.module.css` 用它们。已验证：真实 app 深浅两色截图、typecheck、lint。
- [x] 2026-12-08：侧栏收起时会话头的「N 个会话需要你」点击改为展开侧栏，不再打开看板（PRD v1.305）：`session-header/SessionHeader.tsx`，`e2e/status.spec.ts` 跟着改。
- [x] 2026-12-08：启动画面的合色修卡顿和放不完（PRD v1.304）：`public/boot.js` 把字标拆成每字母每层一个 HTML 盒子、动画停在第一帧等 `start()`，`main/windows.ts` 显示窗口后调用；恢复到会话时、启动中途点开会话时都放完再淡出；欢迎页接管后底色透明。已验证：Chromium trace 里合色期间启动画面的动画全部在 compositor 上（改前飞入 12 个 `compositeFailed`）、`e2e/smoke.spec.ts`、typecheck、lint、`wavi-logo.test.ts`。未做：欢迎页接过 W 后的滑动（`mark-entrance.ts` 动画 `<svg>` 根元素的 scale / translate）仍在主线程。
- [x] 2026-12-08：新增智能体 DeepSeek Harness（`dsh`，PRD v1.303）：GUI 走 `dsh --profile acp`（`DSH_PERMISSION_MODE` 两档：询问 = workspace-write、完全访问、`session/resume` 不重放、`kind: other` 的工具行按名字认），CLI 走 `dsh-tui`（没装时 新建会话 的 CLI 段灰掉，其余入口改开 GUI），找不到 `dsh` 时用桌面版里的启动器。已验证：typecheck、lint、相关 vitest、真 dsh 的 ACP 握手（`dsh-handshake.test.ts`）、`dsh-tui -- "say hi"` 在 pty 里提交了提示词。未做：dsh 的 hooks、读 dsh 自己的会话文件补历史、官网。
- [x] 2026-12-08：Worktree 视图每一行的悬停卡（PRD v1.302，Figma 133A / 133A′ / 133C）：`panels/worktree/WorktreeHoverCard.tsx`（卡片）、`model.ts` 的 `worktreeCard`（卡里的字）、`gui/HoverCard.tsx` 的 `useHoverCards` 和 `besideClosest`（整个视图一张卡、换行立即换卡、放在右侧栏左边）；去掉行上的路径 `title`。已验证：typecheck、lint、lint:deps、lint:dead、`src/renderer/panels/worktree` 和 `src/renderer/gui` 的 vitest、`e2e/worktree-panel.spec.ts`（深浅色截图 `133a-worktree-hover`）。未验证：有冲突 / PR 的行的卡（只有模型和样式，e2e 没造这两种数据）。
- [x] 2026-12-08：内置浏览器「标注」（PRD v1.301，浏览器升级第 2、3 项，Figma 132）：工具栏「标注」⇧⌘E（`shared/browser.ts` 的 `pageChord`），截图上元素 / 框选、编号、说明，「发给 <agent>」把带编号的截图（`main/browser/annotate.ts` 写到 `/private/tmp/wavi-shots/<会话>/`）和文字放进输入行；元素信息由 `annotate.ts` 经 v1.299 的 debugger 会话取；渲染端 `panels/browser/annotate/`，未发送的标注在 `store.ts`，页面载入或跳转时清掉（`BrowserPageState.documents`）。已验证：typecheck、lint、lint:deps、lint:dead、相关 vitest、e2e `browser-annotate.spec.ts` 4 条（深浅色截图在 `test-results/browser-annotate/`）。未验证：React 开发模式页面的组件名和源码位置（只有假 fiber 的单测）。
- [x] 2026-12-08：内置浏览器预览 worktree 里的 `.html` 文件（PRD v1.300，浏览器升级第 4 项）：本机分区的只读 `wavi-file:` 协议（`main/browser/file-scheme.ts`、`host.ts` 的 `serveWorktreeFile`，`index.ts` 注册），终端里 `.html` 路径单击和文件视图双击在内置浏览器打开（`state/link-actions.ts` 的 `openHtmlFile`），右键「预览」仍看源码。已验证：typecheck、lint、lint:deps、lint:dead、相关 vitest、e2e `browser-file.spec.ts` 4 条（CSS / JS / 图片加载，`..` 与符号链接出不去，别的 worktree 的 id 被拒，外部网站分区进不来，文件视图双击）。未验证：`browser-panel.spec.ts` 的 `a hidden page gives the keyboard back`、`the sidebar row…`、`a sign-in pop-up…` 在改动前同样失败。
- [x] 2026-12-08：agent 能操作内置浏览器 `wavi browser …`（PRD v1.299，浏览器升级第 1 项）：`main/browser/cdp.ts`（每页一个 debugger 会话）、`agent.ts`（十条命令）、`host.ts` 的 `park`（右侧栏关着时，页面临时 visible 并放到应用界面后面，最后一条命令 2 秒后再 hidden）。已验证：typecheck、lint、lint:deps、lint:dead、`src/shared/dispatch.test.ts` 和 `src/main/browser`、`src/main/dispatch` 的 vitest、e2e `browser-agent.spec.ts` 12 条（右侧栏关闭下 open / snapshot / click / type / press / screenshot / console / network / eval，外部网站被拒，另一个 worktree 看不到，DevTools 提示）。未验证：`browser-panel.spec.ts` 在 `a hidden page gives the keyboard back` 失败（改动前同样失败，macOS 键盘焦点），其后 11 条没跑。
- [x] 2026-12-08：内置浏览器打开本机的自签名 https 开发服务器（PRD v1.298，浏览器升级第 5 项）：`main/browser/host.ts` 的 `setCertificateVerifyProc`，`shared/browser.ts` 的 `isLoopbackHost`。已验证：typecheck、lint、`src/shared/browser.test.ts`、e2e `browser-panel.spec.ts`「https on this machine…」（localhost 打开，同一服务换名 site.example 仍被拒）。浏览器升级第 1–4 项（agent 操作页面、选中元素发给 agent、截图标注、`.html` 预览）在设计中。
- [x] 2026-12-08：会话头搬出卡片（PRD v1.297，Figma 131E `2252:10669` / 131E′ `2252:11022`）：每格会话头是窗口顶上 44 高的一行、画在窗口底色上，卡片从它下面开始（上沿 44，右、下各留 6）；去掉终端整块下移和渐进模糊（`headroom.ts`）、会话头里的分支名；右侧栏的工具在同一行。红绿灯、侧栏顶上的按钮和标签共用 44 行的中线（22）。
- [x] 2026-12-08：Worktree 标签页（PRD v1.296，Figma 131 `2226:9769`）：侧栏一行一个 worktree，会话是主区顶上的标签页，+ / ⌘T 新开，⌃Tab / ⇧⌘[ ] 切换，标签可拖动排序、双击重命名、右键菜单；分屏每格画自己 worktree 的标签；`worktreeTabs` 存行代表会话。
- [x] 2026-12-08：输入框和发送按钮去掉彩色（PRD v1.295，撤回 v1.269 的输入框三色边和镀银发送键）：`gui/Chat.module.css` 的 `.composer` / `.round` 回到 v1.269 之前，`tokens.css` 删掉 `--chrome*`、`--iris-ring`、`--rim-*`；官网未改。
- [x] 2026-12-08：全屏时侧栏左上角的 WAVI 换成反白牌（PRD v1.293）：`ui/wavi-logo.ts` 的 `plateSvg`，`sidebar/Sidebar.tsx` 直接画。已验证：typecheck、lint、`wavi-logo.test.ts` 和 `src/renderer/sidebar` 的 vitest。
- [x] 2026-12-08：智能体标志换回黑白单色（PRD v1.292，撤回 v1.273）：`ui/AgentIcon.tsx` / `.module.css` 回到 v1.273 之前（保留默认 16），手机 `Glyphs.swift` 的 `AgentMark` 去掉 `Chrome`；官网未改。已验证：typecheck、lint、lint:dead、`src/renderer/ui` 和 `styles` 的 vitest、xcodebuild、设置 · 智能体深浅色截图。
- [x] 2026-12-08：GUI 对话的派发树（Figma 68′）对 Codex 和 ACP agent 也画（PRD v1.291）：认出 Codex 包在 `zsh -lc` 里的 `wavi run`，ACP 的 shell 调用记下 `rawInput.command` 和 `rawOutput` 的输出。已验证：typecheck、相关 vitest；未在 app 里实测。
- [x] 2026-12-08：图标描边从 1.75 加粗到 2（PRD v1.290）：`ui/glyphs.ts` 的 `GLYPH_STROKE_WIDTH`，手机图标重新生成。已验证：typecheck、lint、`src/renderer/ui` 和 `phone-assets.test.ts` 的 vitest。
- [x] 2026-12-07：全部图标从 Phosphor Fill/Bold 换回 Hugeicons stroke-rounded（PRD v1.289）：`ui/glyphs.ts` 取 `@hugeicons/core-free-icons` 的数据并用 `glyphElements` 画（线宽 1.75，快速开启为实心 FlashIcon），`ui/icons.tsx` 与 `phone-assets.test.ts` 共用，`ios/.../Icons` 重新生成，移除 `@phosphor-icons/core`；已验证：typecheck、lint、lint:deps、lint:dead、相关 vitest、xcodebuild、深浅色截图（主窗口、GUI 会话、设置）；`npm run check`、`e2e/session-meta.spec.ts` / `git-panel.spec.ts` / `gui-session.spec.ts`（`gui-session` 的「发出的消息飞入」「回到最新」「/ 命令列表」三条在改动前的基线上同样失败，与本改动无关）。未验证：真实 app 里的「思考」行、iPhone 上的图标。
- 2026-12-06：发布 v0.25.0（GUI 会话空闲释放、设置 · 指令、看板任务卡覆盖所有会话、镀银 agent 标志、死代码清理和 knip 检查，PRD v1.273–v1.288）。
- [x] 2026-12-06：GUI 会话的智能体空闲 1 小时后释放进程，会话留在侧栏（空闲），下一次发消息 / 改模型 / 回退代码时在原对话上重新启动（PRD v1.288，F23「空闲释放」）：`main/gui/host.ts` 的空闲计时、`wake`、`GuiSession.dormant`，`driver.ts` 的 `backgroundWork`、`claude-stream.ts` 的 `createClaudeTaskTracker`。已验证：typecheck、lint、`src/main/gui` 的 vitest、`e2e/gui-idle-release.spec.ts`。未验证：真实 Claude 的后台 Bash / subagent 事件、`npm run check`。
- 2026-12-06：死代码审查的后续小修：关闭的会话不再留打字记录（`pruneTyping`）；看板浮层只有一格时标题保持主色（`data-tiles`）；「从 main 更新」后本地基线没跟上时按钮下方写原因（`baseNotCaughtUp`）；设置写盘失败发系统通知（PRD v1.286，删掉无人订阅的 `onSaveError`）。已验证：typecheck、lint、相关 vitest、`e2e/overview.spec.ts`。手机 Ship 的 edit / pushRefused 留到手机 git 按钮那一轮 Figma。
- 2026-12-06：死代码检查进 `npm run check`：knip（`lint:dead`：没人用的文件、导出、依赖）、`noUnusedLocals` / `noUnusedParameters`、`src/renderer/styles/dead-styles.test.ts`（没人用的 CSS module class、`tokens.css` 变量、没人写的 `[data-*]` 选择器）、`src/shared/i18n-keys.test.ts`（没人读的 `defineMessages` 键）；按需运行的 `npm run audit:fields` 列出生产代码只写不读的字段。顺带删掉 `usePr` 和 `issueStateLabel` 里没人读的状态词。
- 2026-12-06：主进程算出但没有人读的结果字段清理：删掉 `WorktreeCreateResult.copyFailures` / `fetchFailed` / `baseNotSaved`（fetch 失败和没写进去的基线仍写主进程日志，PRD v1.170）、`RootGit.changesError`、`InstructionWriteResult.error`、`PrCreateResult.reason` / `step`、`WriteResult` 失败时的 `message`（连带 pr-writer 的 stderr、退出码和提示文案）、`ShipPullBaseResult` 失败时的 `from` 与冲突时的 `checkout` / `message`、`ShipSyncResult` 失败的 `step`、`ShipMainRequest.paths` 和 `shipToMain` 的提交步骤（`ShipMainResult.committed` / `step`；两个调用方都传 `paths: null`，提交走 `pr:commit`）。已验证：`npm run typecheck`、`lint`、`lint:deps`、相关 vitest、e2e `git-button` / `pull-requests` / `instruction-files` / `new-session` / `merge-chain`；全量 vitest 一次有 `issue-watch/watcher.test.ts` 的 3 个失败（负载），单独重跑通过。
- 2026-12-06：磁盘文件和进程间消息的死字段清理（PRD v1.285）：删掉归档标记的 `dirty`、`IssueAcceptance.timedOut`、`IssueRecord.reason` / `note`（连带上报的 `note`、`awaiting.because`、`dropped.reason`，`claimIssue` 不再返回值，原因改写进日志）、`RemoteDevice.pairedAt`、`daemon.json` 里除 `pid` 以外的字段和守护进程 `hello` 的 `appVersion`；归档标记的 `commit`、`ScheduledBy.planned`、issue-watch 的 `url` / `author` / `rounds`、`IssueApproval` 三项继续写，给 v0.23–v0.24 读（代码里有注释）。
- 2026-12-06：手机协议死字段清理第 2 轮（Mac 发给手机、两边都不读的字段）：删掉 `RemoteShip.submitBlocker`、`FailingCheck.runId` / `jobId`（连带 `actionsIds`）、`BoardProject.fetchedAt`、`FilePreview.size`、`unknown` 聊天项的 `type`、`RemoteSession.model` / `parentId`（连带 `remoteGroups` 的 `parents`）、`RemotePhoto.name`（手机仍发，Mac 不再校验）、`RemoteStatus.enabled`，Swift 侧同步删 `RemoteSession.model` / `parentId`、`BoardItem.url` / `BoardPr.url`、`RemoteFilePreview.size` 和 `WireTests` 的忽略项；Mac 仍发 `RemoteChecks.edited`、`BoardItem.url` / `BoardPr.url`（旧版手机把它们当必填，协议只加不改），手机不再读，`WireTests` 忽略项带注释；`ChecksSummary.passed` 桌面有读者，保留。`REMOTE_PROTOCOL` 不变。
- 2026-12-05：桌面端死代码清理（Dead-code sweep: unread exports, fields, CSS, tokens, data attributes, i18n keys removed）：删掉没有生产代码读的导出、类成员、字段（含 `getContextHistory` IPC、PR 详情里除未解决线程数外的评论内容、仓库合并方式查询）、CSS class、token、`data-*` 属性和 i18n key；两处行为变化：PR 的未解决评论数现在计入每一个未解决的 review thread（之前只计带 path 且评论正文非空的）；Ship 预检不再查询仓库的合并方式。已验证：`npm run check`、`--noUnusedLocals` 两个 tsconfig。
- 2026-12-05：GUI 会话里发出的非图片文件画成气泡上面的文件签，正文不再带路径（PRD v1.284，Figma 130A / 130A′ / 130C）：`gui/model.ts` 的 `sentFiles` / `userParts`（只拆至少两段的绝对路径，斜杠命令不算），`gui/Feed.tsx`、`Composer.tsx` 的 `Attachment`、`Chat.module.css`，`shared/ipc.ts` 新增 `ui.quickLook` / `fileKinds` / `openPath`（`preload/index.ts`、`main/ui.ts`）；编辑消息时这些路径仍随改过的文字发出（只有文件时可以发空文字），回退把它们放回输入框的附件；末尾路径一个都不存在时当作打的字照原样显示；`main/open-guard.ts` 让「用默认应用打开」拒绝应用和可执行文件。已验证：typecheck、lint、`gui/model.test.ts`、`main/open-guard.test.ts`、`e2e/gui-session.spec.ts`（假 agent，深浅两套截图；第一条「shows the chat, not a terminal」整文件跑时失败一次、单独跑通过，改动前的代码上单独跑也失败过）。未验证：真实 app 里的快速查看面板、访达和默认应用打开（e2e 只记录了调用）、`npm run check`。
- 2026-12-05：修重启后仍在跑的会话被新进程顶掉、收件箱丢失（PRD v1.283）：`src/main/pty/index.ts` 按守护进程的会话列表续等慢的 attach，`session-terminal.ts` 接不上时带对话 id 恢复，守护进程记下 app 关着时的 `WaviInbox`。已验证：typecheck、lint、lint:deps、相关 vitest、`e2e/dispatch.spec.ts` 与 `e2e/persistence.spec.ts`（假 Claude 和真守护进程）；未验证：真的 `claude` 带多个会话重启。
- 2026-12-05：官网 v3 上线前三处：中英文案按 copywriting 规则收紧（短句、主动语态、「免费开源」提到首屏，标语和页脚两行不动）；首屏动画开场就显示压暗的窗口，输入框挪进首屏（原来窗口第 8 秒才出现）；分享封面换成新首屏的样子：黑底线框、铬色 WAVI、`Hand your tasks to your own agent army.`、首屏派活窗口，从站点首屏按 1200×630 渲染成 `site/public/og-3.png`（2400×1260），删掉 `og-2.png`（换名让 X 重新抓图）。已验证：`site` 的 `npm run check`、`npm test`、首屏 0.3 / 1 / 9 秒截图、八节动画启动。
- 2026-12-04：官网 v3 上线代码（PRD v1.282，Figma S8 `2189:2`）：`site/` 整页换成新首页，首屏 + 智能体带 + 八个功能区（每区一个真窗口画的动画，一对的带标签页）+ FAQ + 页脚；动画是 `site/src/scripts/home/` 里的客户端脚本，无 JS 和「减少动态效果」时每区显示静态图（`still-*.webp`）；字体换成 Michroma / Inter / JetBrains Mono / Noto Sans SC 自托管子集；删掉旧的 Agents / Board / Windows / Appearance 等区块和 DM Sans / Source Serif 子集。已验证：`site` 的 `npm run check`、`npm test`、`npm run build`、1440 和 390 宽中英文整页截图、减少动态效果和关 JS 的截图。未验证：Vercel 上的部署；真实浏览器里的 Safari / Firefox。
- 2026-12-05：桌面智能体标志最小 16 px（PRD v1.280，看板 #11（desktop part #12, phone part #13））：`ui/AgentIcon.tsx` 默认 16，原来 12 / 14 的调用处改成 16，行高不变，标志和文字的间距不变（文字右移 2–4 px）。已验证：typecheck、lint、相关单测、改动界面的 e2e、新旧构建的位置对比和深浅两套截图。派活图二级节点也已对比截图。没做：手机 14 → 16 pt（另一个改动）。
- 2026-12-05：侧栏选中态改成 129B「底色 + 发丝边」并去掉会话之间的连线（PRD v1.281，Figma 129 `2203:7858`）：`sidebar/SelectionDrop.module.css`（`bg/selected` + `border/default`，镀银 `--drop-*` token 删除）、`selection-drop.ts` 静止圆角 10 → 5（弹簧动效不变）、`Sidebar.module.css` 整组圆角 5、`SessionRow.module.css` 多选时当前行不再叠底色；`SessionRow` / `SubagentRow` / `FoldRow` 的连线样式和 `.opens` / `.pass` 删除，`--radius-tree` 删除。已验证：typecheck、lint、`src/renderer/sidebar` 单测、真实 app 深浅两色截图（单选、收起的主对话、成员选中、⌘ 多选、移动中）。同日删掉只为连线服务的 `tree` / `opens` / `pass` / `line` 字段（`model.ts`、`SessionRow` / `SubagentRow` 的 `data-tree`，单测改用深度和顺序断言结构，`e2e/dispatch.spec.ts` 去掉断言连线结尾的一行）。
- 2026-12-05：设置 · 指令（PRD F27，Figma 128 `2196:7612`）做完，已合进 main：`src/shared/instruction-files.ts`、`shared/agents.ts` 的 `instructionFile`、`shared/ipc.ts` 的 `InstructionsApi`、`src/main/instruction-files.ts`、`src/preload/index.ts`、`src/renderer/settings/InstructionsPane.tsx` / `.module.css`、`instructions-model.ts`、`SettingsApp.tsx`。已验证：typecheck、lint、`instruction-files` 和 `instructions-model` 单测、`e2e/instruction-files.spec.ts`（临时 HOME、假 agent，深浅两套截图）、`e2e/settings.spec.ts`。`npm run check`：typecheck、lint、依赖规则通过；全量 vitest 有 2 条超时类失败（`issue-watch/watcher`、`usage-stats/service`，本分支未改），两个文件单独重跑 36/36 通过。未验证：真实 app 里和真实的各家 CLI（路径来自文档，除 Claude Code 外没实测）。
- 2026-12-05：看板拆出子卡的动效改为「从父卡端点长出」（PRD v1.278，作者在对比页选 A）：一颗芽沿连线（`offset-path`）跟着线头走到位，子卡从左边缘展开、文字淡入；带会话建出的卡落定后图钉再落下，「动态」补一行「派发」。`tasks/TaskBoard.tsx`、`TaskBoard.module.css`、`Note.module.css`、`motion.ts`、`model.ts`。已验证：`npm run check`、`tasks-board` / `tasks-dispatch` e2e，以及暂停动画逐帧截取的 1 张、3 张拆分画面。未验证：深色主题下的芽（逐帧只截了浅色）。
- 2026-12-04：侧栏等处新建的 agent 会话自动上任务看板（PRD v1.278）：`tasks/session-cards.ts`（建根卡、标题跟随、换项目时卡一起换），`dispatch/handler.ts` 的 `wavi run` 不带 `--task` 时在派活方的卡下加子卡，`dispatch/task-deliver.ts` 的主理人不另建卡。自动建的卡带 `Task.followsSession`（只有它们跟随标题、贴出时视口不平移），建卡和绑定是 `tasks.create` 的一次调用（`TaskDraft.sessionId`，`main/tasks`）。已验证：typecheck、lint、lint:deps、`npx vitest run src/renderer/tasks src/renderer/dispatch src/renderer/state src/main/tasks src/shared`、`e2e/tasks-board.spec.ts`、`e2e/tasks-dispatch.spec.ts`（假 agent）。未验证：真实 agent CLI、GUI 会话、手机 / 定时任务 / 自动领取 issue 这几个入口的实机操作、`npm run check`。
- 2026-12-04：新建会话的智能体下拉每一行带智能体标志（PRD v1.276）：`new-session/SheetMenu.tsx` 的 `SheetMenuItem.mark`、`NewSessionSheet.tsx`。已验证：typecheck、lint、`new-session` 单测、深浅两套下拉截图。
- 2026-12-04：看板「任务」的 贴一张 / 加子任务 框改用 GUI 输入框的部件，卡片可带附件（PRD v1.275，Figma 127 `2157:7075`）：`tasks/Compose.tsx`、`tasks/LeaderPickers.tsx`（厂商和模型合成一个 agent · 模型菜单）、`gui/Composer.tsx` 导出 `AgentModels`、`shared/task-board.ts` 的 `Task.attachments`、`main/tasks/attachments.ts`（复制到 `<userData>/task-attachments/<taskId>/`）、`dispatch/task-deliver.ts`（`Attached files:`，Claude 主理人加 `--add-dir`）。已验证：typecheck、lint、相关单测、`tasks-board` / `tasks-dispatch` / `gui-session` / `gui-switch` e2e（假 agent；`gui-session`「回到最新」一条改动前就失败）。未验证：交互式 TUI 里读附件是否弹权限框（无头实测 Claude 需要 `--add-dir`，Pi / Cursor / Grok 不需要；Codex 因服务端 503 只测了 sandbox）。
- 2026-12-04：重开 app 后 GUI 会话报「Couldn't start claude: session already exists」：启动时所有 GUI 会话同时向 daemon `attach`，回答按顺序排在其他会话最多 16 MB 的保留行和 main 的重放之后，`src/main/pty/pipes.ts` 的 list / attach 5 秒超时先到，`GuiSession.begin` 转去 `spawn`，被还活着的同 id 会话拒绝。三个超时改为 60 秒（daemon 死掉由 `lost()` 立即结束等待）。已验证：typecheck、lint、`pipes.test.ts`（新增一条，旧超时下失败）、`gui/host.test.ts`。未验证：真实 app 里 10 个以上 GUI 会话重开。
- 2026-12-04：删除同任务多解（PRD v1.274；作者认为没用）：入口、弹框、汇报、看板那一节和对比条、合并后那一行、`attemptGroups`（读取时忽略）、⇧⌘N。官网暂不改（01 Agents 仍列着这一项）。已验证：`npm run check`、`e2e/menu-keys.spec.ts`、`e2e/cjk-input.spec.ts`、`e2e/no-dead-ends.spec.ts`、`e2e/dispatch.spec.ts`。
- 2026-12-04：智能体标志改成铬金属（PRD v1.273）：桌面 `src/renderer/ui/AgentIcon.tsx` 和官网 `site/src/components/home/AgentMark.astro` 用 SVG filter，手机 `ios/Wavi/Views/Glyphs.swift` 用 SwiftUI。已验证：typecheck、lint、设置 · 智能体 19 家深浅截图；官网 `npm run check`、`npm test`、构建后截图；手机 `xcodebuild` 构建、12–28 pt 深浅截图。
- 2026-12-03：发布 v0.24.0（唯一外观、镀银 logo 和强调色、git 改成会话头一个按钮并可撤销创建 PR、看板「任务」页签、协作队伍折叠、GUI 摘要行和图片预览、额度刻度条，PRD v1.243–v1.272）。
- 2026-12-03：创建 PR 可以撤销（PRD v1.272，Figma 120″ `2149:5740`）：`git-actions/run.ts`（`cancelCreatePr`、`undoPr`）、`main/pull-requests.ts` 的 `closePullRequest`、`shared/git-button.ts` 的 `withoutUndonePr`。已验证：相关单测、`e2e/git-button.spec.ts`、深浅两套提示截图。未验证：真实 GitHub 上的 `gh pr close` 和删远程分支。
- 2026-12-03：GUI 的 Claude 会话被停止后侧栏不再一直显示运行中：`-p` 下 `interrupt` 不发 Stop hook（PRD §6.17 实测），`src/main/gui/host.ts` 按 `result` 的 `error_during_execution` 补发 stop。已验证：typecheck、lint、`host.test.ts`、`claude-driver.test.ts`。
- 2026-12-03：右键收起的主对话可「关闭 N 个会话」，连同派出的子会话一起关闭（PRD v1.271）：`src/shared/session-group.ts` 的 `dispatchDescendants`、`state/session-actions.ts` 的 `openSessionContextMenu`。已验证：typecheck、lint、`session-group.test.ts`、`e2e/persistence.spec.ts` 的 collaboration groups 四条。
- 2026-12-03：侧栏项目头的文件夹图标按项目上色（PRD v1.270，Figma 126 `2116:6782`）：`src/shared/project-color.ts`、`types.ts` 的 `Project.color`、`workspace-file.ts` 加载时补色、`workspace-model.ts` 的 `addProject`、`tokens.css` 的 `--project-1` … `--project-8`、`sidebar/ProjectHeader.tsx` / `.module.css`、`Sidebar.tsx`。`workspace-model.ts` 的 `serializeWorkspace` 存下颜色。已验证：`npm run check`（`issue-watch/watcher.test.ts` 超时一次，单独重跑通过）、真实 app 里 3 个项目深浅两套的颜色和截图、退出后颜色写进工作区文件、删掉中间项目重启后其他项目颜色不变。
- 2026-12-03：镀银做强调色（PRD v1.269，Figma 125 `2112:5662`）：`tokens.css` 的 `--chrome` / `--chrome-finish` / `--iris-ring` 和实色深浅两套 `--drop-*`，`Chat.module.css` 的 `.round`（发送 / 停止）和 `.composer::after`（聚焦时的三色边）。已验证：深浅两套截图（空闲 / 输入中）、typecheck、lint。
- 2026-12-03：新 logo 落地（PRD v1.268，Figma 字形 `2090:301`、母版 `2105:268`、启动 124 `2103:87197`、官网 R `2100:110120`）：`src/renderer/ui/wavi-logo.ts` 是唯一来源，`wavi-logo.test.ts` 写出 `build/icon.svg` / `icon-ios.svg`、`public/boot-logo.js`、官网 `logo.svg` / `wordmark.svg`，`scripts/make-icon.sh` 生成 icns、iPhone AppIcon、官网 favicon；`boot.js` 改播「合色」并把 W 交给欢迎页（删 `boot-worker.js`），欢迎页标志换成 `ChromeLogo`、入场改成合色（删 `mark-segments.ts`），官网首屏加镀银字标；全屏时侧栏左上角显示镀银 WAVI（`Sidebar.tsx`，`data-fullscreen` 下才显示）；字形和 `ChromeLogo` 放在 `src/renderer/ui/`，侧栏和欢迎页都能用。未做：OG 分享图里的旧 logo。
- 2026-12-03：主题和对话字重加回来（PRD v1.267，Figma 123G `2081:4902` / 123G′ `2081:5078`）：外观第一节「通用」有界面语言和主题（跟随系统 / 浅色 / 深色，`src/main/appearance.ts` 设 `nativeTheme.themeSource`，`src/renderer/theme.ts`、`public/boot.js`）；对话加字重（细 / 常规 / 中等）。已验证：`npm run check`（机器高负载时 3 个超时类用例失败，单独重跑通过）、`e2e/appearance.spec.ts`、`e2e/settings.spec.ts`。⌘K 里的主题命令没有加回。已合进 main（2026-12-03）；真实 app 里还没看过。
- 2026-12-03：GUI 对话里两段文字之间只剩一行摘要（PRD v1.266 ①–⑤，Figma 第 119 节 `2027:2068`）桌面端做完：`src/renderer/gui/model.ts` 的 `stepParts` / `groupView`、`Feed.tsx` 的 `ToolGroup`；工具的词和图标经 `phone-assets.test.ts` 生成进手机的 `Shared.json`（`toolWords`，⑦）。已验证：相关单测、`e2e/gui-session.spec.ts`、深浅主题截图。没做：手机端界面（⑥，另一个会话）；手机端按 `toolWords` 的 `groupOne` / `otherToolOne` 写英文单数（另一个会话）。真实 app 里还没看过。
- 2026-12-03：你的消息气泡、输入框和改消息的编辑框的圆角换成 superellipse（PRD v1.264 / v1.265）：`src/renderer/styles/tokens.css` 的 `--radius-smooth` / `--corner-smooth`，`src/renderer/gui/Chat.module.css` 的 `.bubble`、`.composer`、`.editBox`；内边距、底色和其他圆角不变，手机不变。
- 2026-12-03：唯一外观（PRD v1.263，Figma 123 `2059:91019`）已做完，分支 `jacoy/v1-263`，未合进 main：主题跟随 macOS（设置和 ⌘K 里没有主题选项）；窗口只有不透明一种（删 Liquid Glass / vibrancy、实心玻璃、背景图片、全屏光场、导入主题、两个不透明度，`electron-liquid-glass` 依赖删除）；浅色白纸黑字；设置的外观 / 终端 / 对话合成一页（123D，没有「恢复默认」）；图标换 Phosphor Fill（只有三点和单笔画的勾、加、减、叉、尖角、空心圆和方框、文字格式用 Bold，见 `src/renderer/ui/glyphs.ts`），手机图标一起换；额度标签用 agent 标志。真实 app 和 iPhone 上还没看过。
- 2026-12-02：桌面 GUI 对话去掉 agent 和用户头像（PRD v1.262）：`src/renderer/gui/Feed.tsx`、`Chat.module.css`、派活报告卡、设置 · 对话的头像一节；手机不变。
- 2026-12-01：git 减法（PRD v1.261）已做完，分支 `jacoy/git`，未合进 main：[x] 删 PR 自动修复和「通过后合并」；[x] 删后台审阅（推送前、一轮结束、审阅卡片）；[x] 删 Git · 变更 页签（行内评论、已看、勾选、PR 行、自动领取的报告块），Git 面板只留图谱；[x] git 按钮菜单加「审阅」、「批准 #N」移到主按钮、按钮始终显示；[x] 删掉因此没有调用方的 ship / pr IPC。未验证：真实 agent 收到审阅命令后的行为（e2e 用假 Claude；Codex、OpenCode、Grok 的 CLI 和各家 GUI 会话没实跑）；真实 app 里还没看过。下面 v1.257 及以前提到变更页签、后台审阅、自动修复的条目以本条为准。
- 2026-12-01：修 app 重启后消息送不进仍在跑的 Claude 会话（PRD v1.260）：收件箱存盘（`src/main/dispatch/inbox-store.ts`），会话结束或重开时删（`src/main/pty/index.ts`），`wavi send` 的回答说明已送达 / 没送出 / 还在送（`src/renderer/dispatch/handler.ts`）。已验证：`npm run check`、`e2e/dispatch.spec.ts`（含重启用例，假 Claude + 真守护进程）。没用真的 `claude` / `codex` / `pi` 验证；已合进 main（2026-12-01）。
- 2026-12-01：GUI 图片预览的两处修复（PRD v1.246 / v1.258）已做完：预览打开时的按键、缩略图上的 ⏎ 不再回答等待中的权限 / 提问卡片（`src/renderer/gui/ChatPane.tsx`）；输入框未发图片的标识带上会话（`model.ts` 的 `draftImageKey`），关闭预览时焦点回到打开它的那张缩略图本身，两个会话的图片标识相同（同一个文件、ACP 条目 id）也不会跳到另一个会话；那张缩略图在预览期间被重建时按标识找回。已验证：`npm run check`、`e2e/gui-session.spec.ts`（含新增用例）。真实 app 里还没看过。
- 2026-12-01：侧栏「更新」只在查到新版本时出现，版本号和检查更新挪到设置导航底部（PRD v1.259，Figma 121 `2052:3074`，`src/renderer/sidebar/UpdateStatus.tsx`、`src/main/updates.ts`）：已合进 main（2026-12-01）；发布版里后台真查到新版本的情况没验证。
- 2026-12-01：GUI 输入框里还没发出的图片单击打开预览（PRD v1.258）已做完：`src/renderer/gui/Composer.tsx`（输入框自己的 `ImageGalleryProvider`，← → 只换输入框里的图片）、`model.ts` 的 `draftGalleryOf`。已验证：`npm run check`、`e2e/gui-session.spec.ts`（含新增用例，深浅主题截图看过）。真实 app 里还没看过。
- 2026-11-30：git 操作改成会话头的一个按钮（PRD v1.257，Figma 页「Git 操作 · 会话头一个按钮」120′ `2047:2308`）：桌面实现做完，已合进 main（2026-12-01）；真实 app 里还没看过。一张表 `src/shared/git-button.ts`、按钮 `session-header/GitButton.tsx`、每次点击一件 git 操作 `src/renderer/git-actions/`；Git · 变更 去掉出口区，Ship 块、扫一眼、基线 CI 和基线的自动修复删除。手机的按钮和菜单另开一轮 Figma（这一版界面不改，出口文字和挡住的原因从同一张表读）。
- 2026-11-27：额度和 context 改成 40 根刻度条，桌面和手机一样（PRD v1.256，Figma 118 `2022:89107`，`src/renderer/session-meta/UsageRows.tsx`、`ios/Wavi/Views/ContextSheet.swift`）：GUI context 浮层、CLI 会话头的两个浮层、设置 · 额度；套餐窗口带「时间过了多少」的粗刻度；手机显示按模型的窗口。分支 `jacoy/usage-tick-gauges`，未合进 main；真实 app 和真机里还没看过。
- 2026-11-27：关闭会话时它在任务看板上的便利贴一起删除（PRD v1.255，`startSessionCardCleanup`，`src/renderer/tasks/actions.ts`）：关闭会话、删除 worktree、移除项目都会删掉绑定的卡和子卡，可 ⌘Z 撤销；归档保留。
- 2026-11-26：修复终端里右键（双指点按）链接时，菜单弹出的同时网页已在内置浏览器打开（PRD F17 要求右键只出菜单）：xterm.js 任意鼠标键松开都会激活链接，现在只有主键单击打开；文件路径链接同样修复。`xterm-surface.ts` `isOpenClick`；e2e `browser-panel.spec.ts`（面板关着时右键，修复前失败）。
- 2026-11-27：右侧栏按会话记住（PRD v1.254，`rightPanelBySession`，`src/renderer/state/workspace.ts`）已做完，2026-11-27 合进 main（分支 `jacoy/brisk-yak`）。右侧栏里发起的切换带着当前视图走（`showSessionKeepingPanel`），副窗口里点链接和路径改为外部打开。真实 app 里还没手动看过。`e2e/browser-panel.spec.ts` 的「the sidebar row and the overview show the port」在改动前的提交上就失败（v1.247 起侧栏不再画端口标签），还没改。
- 2026-11-26：[x] auto-merge / 合并队列时的出口区（PRD v1.253，Figma R1 `2018:1895`）：没有出口按钮、「⋯」在开关行末尾；关掉「通过后合并」可移出合并队列（`dequeuePullRequest`，真实仓库上未验证）；PR 合并面板检查行和 PR 行同一个数。分支 `jacoy/pr-auto-merge-exit-zone`，未合进 main。
- 2026-11-26：任务看板补全（PRD v1.252，Figma 117 `2005:544`）已做完，2026-11-26 合进 main（`34f653e`，合并后 `npm run check` 通过）：卡片和画布右键菜单与快捷键、框选和多选（整组拖动、删除）、新建框 厂商 · 模型 · effort（任何装了的 CLI agent 都能当主理人；effort 参数 Claude / Codex / Pi / Grok）、右键或详情「派给主理人…」和失败原因写在卡上、详情里改标题正文与取消 / 恢复、删除后 ⌘Z 撤销（`tasks.restore`）、手动加子卡。同日第二轮：撤销用 main 返回的被删卡、最多依次撤销 20 次、恢复失败可重试；打字送卡片失败写「主理人没收到卡片」，绑定失败不启动会话；出错行折两行、厂商菜单「装了的 · 暂不派发 · 没装的」且不出窗口。相关单测和 `tasks-board` / `tasks-dispatch` / `new-session` / `schedules` e2e 通过（假 agent）。未做：真实 agent 带 `--effort` 等参数实跑；Codex 的 effort 档位是固定的 低–更高（探测到的模型列表不带每个模型的档位）。
- 2026-11-25：任务看板（PRD v1.249，Figma 115A4）开工：设计定稿；共享契约 `src/shared/task-board.ts`、`TrApi.tasks`（`TaskApi`，preload 已接）已提交，纯逻辑 19 个单测通过；基线 `npm run check` 改动前通过（304 个测试文件、4089 个用例）。下面「进行中：任务看板」是剩下的步骤。
- 2026-11-25：GUI 对话显示 agent 回传的图片、所有缩略图点开预览（PRD v1.246，Figma 112F–112H）已做完：Claude / Codex（app-server 与 rollout）/ Pi / ACP 的工具结果和消息里的图片存成 `sent-<哈希>` 文件，`tool` / `text` 条目多 `images`（`src/shared/transcript-chat.ts`，手机不发）；工具行下方 120 高缩略图（折叠时也显示）、正文 markdown 本地图片；预览层 `src/renderer/gui/ImagePreview.tsx`（本会话图片一组，缩放平移、在 Finder 中显示、复制图片 `ui.copyImage`，⎋ 只关预览）。已验证：单测、typecheck、lint、`e2e/gui-session.spec.ts` 新增用例；未验证：真机按 ⌘= 时 View 菜单的字号加速键是否抢先于预览。
- 2026-11-25：GUI 的 Claude 会话恢复任务清单（PRD v1.244，`src/main/gui/launch.ts` 的 `guiEnv`）已做完：启动时设 `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`、`CLAUDE_CODE_ENABLE_TASKS=0`，Claude 用 TodoWrite。已做完：任务清单和提问卡片改成贴在输入框上的托盘（PRD v1.245，Figma 113A / 113D′，`src/renderer/gui/Todos.tsx`、`Cards.tsx`、`ChatPane.tsx`）。
- 2026-11-25：全屏且侧栏折叠时，会话头的折叠按钮图标对齐终端文字（PRD v1.248，`session-header/SessionHeader.*`）已做完。真实 app 里还没看过。
- 2026-11-25：侧栏会话行固定两行（标题行 + 分支行），行距 4px，时间不写 ago / 前，`needs_you` 改给分支行上色（PRD v1.247，`sidebar/SessionRow.*`、`format-elapsed.ts`）已做完。真实 app 里还没看过。
- 2026-11-25：协作队伍默认折叠（PRD v1.243，Figma 111 / 111′）三步都做完：侧栏（`src/shared/session-group.ts`、`sidebar/FoldRow.tsx`，选中底色罩住整组，`expandedGroups`）、看板卡片的成员摘要（`overview/CardMembers.tsx`）、手机（`RemoteSession.parentId` / `group`，会话列表和看板）。手机端只在测试宿主里看过截图，没连着真 Mac 用过；`e2e/overview.spec.ts` 的 :78 / :175 在机器负载高时会失败（改动前后都一样），没有处理。
- 2026-11-25：发布 v0.23.0（F26 自动领取 GitHub issue、界面字体 Google Sans 并大一号、GUI 对话表格列宽、运行时阻止 Mac 睡眠，以及手机设置页）。
- 2026-11-24：手机设置页重做（PRD v1.241，Figma 110D / 110E，`ios/Wavi/Views/AppSettingsView.swift`、`ios/Wavi/Model/Format.swift` 的 `connectionStatusText` / `linkDot`）已做完：顶部是头像加 Mac 名字加连接状态行，取消配对放到最后一块，分组改用 fill/subtle 加 hairline、圆角 22。已验证：`xcodebuild test` 通过，顶部和滚到底的深浅色截图对过 110D / 110E；未验证：真机上链路通时的状态行（截图宿主的链路不会是通的，状态行单独出了图）。
- 2026-11-24：手机设置页的选择 sheet 改成玻璃分段控件（PRD v1.240，Figma 110C，`ios/Wavi/Views/AppSettingsView.swift` 的 `PickSheet`）已做完：标题加一个 56 高的分段控件，点一段改值并在约 0.25 秒后关闭，取代 v1.239 的行列表。已验证：`xcodebuild test` 通过，主题 sheet 对过 110C 深浅色；未验证：系统 sheet 的真实玻璃和高度（窗口截图画不出系统的 sheet）。
- 2026-11-24：手机设置页的「主题」和「启动时打开」改成全宽玻璃 sheet（PRD v1.239，Figma 109，`ios/Wavi/Views/AppSettingsView.swift` 的 `PickSheet`）已做完：不再用系统 `Menu`，点一行改值并关闭，高度贴合内容。已验证：`xcodebuild test` 通过，109A / 109B 深浅色四张截图对过；未验证：系统 sheet 的真实玻璃和拖动条位置（窗口截图画不出系统的 sheet）。
- 2026-11-24：手机 context sheet 重画（PRD v1.232，Figma 108，`ios/Wavi/Views/ContextSheet.swift`）已做完：去掉不透明底和 Spacer，用系统玻璃，高度贴合内容；横条换成 40 根刻度（`tickMarks`），压缩点是替换掉的那一根；上下文头一行的百分比不再包胶囊；只显示 5 小时和 7 天窗口（`shownWindows` 去掉带 `scope` 的）；「放进 /compact」用主按钮样式。已验证：`xcodebuild test` 通过，Figma 108A / 108B / 108C 深浅色六张截图对过；未验证：系统 sheet 在真机上的玻璃和高度（窗口截图画不出系统的 sheet）。
- 2026-11-23：手机 App 设置页（PRD v1.231，Figma 105，`ios/Wavi/Views/AppSettingsView.swift`）已做完：会话列表左上角头像按钮推入设置页，标题菜单只剩「设置」和「取消配对」；主题（`WaviApp.swift` 的 `.preferredColorScheme`）、启动时打开、灵动岛和锁屏卡片（`LiveActivities.enabled` / `endAll`）、触感反馈、清除本机缓存（`PhoneCache.wipe()` / `size()`，不动配对和头像）、版本和协议号；新增手机图标 user-round（桌面 `glyphs.ts` 加 `UserRound`）。已验证：`xcodebuild test` 156 个通过（基线 149 + 新增 7），深浅色截图对过 Figma 105A / 105C / 105C′；未验证：真机上的主题切换、系统菜单（105B 的对话框、105D 的主题菜单）在模拟器里的样子。
- 2026-11-24：Wavi 运行时阻止 Mac 空闲睡眠（PRD v1.238，设置 · 自动化 · 电源，`power.keepAwake` 默认开；`src/main/keep-awake.ts`）已做完，合盖睡眠的情况未实测。
- 2026-11-24：GUI 对话表格的列宽和行高（PRD v1.237，`gui/table-cells.ts` 标短单元格，`gui/Chat.module.css` 的表格规则；e2e `gui-session.spec.ts` 加断言）已做完。
- 2026-11-24：界面字号整体大一号（PRD v1.236，`src/renderer/styles/tokens.css` 的 `--text-*`）已做完。
- 2026-11-24：侧栏原来的等宽字（时间、模型、快捷键、计数、版本号）改用 Google Sans 加 `tabular-nums`（PRD v1.235，`src/renderer/sidebar/*.module.css`）已做完。
- 2026-11-24：界面字体换成 Google Sans（PRD v1.234，`@fontsource-variable/google-sans`，`--font-ui` 在 `src/renderer/styles/tokens.css`；对话区默认跟随，`appearance/map.ts`）已做完。
- 2026-11-24：发布 v0.22.0（近黑深色配色、GUI 模型菜单按系列分组，以及手机看板、富文本、context 圆环）。
- 2026-11-24：实色和实心玻璃的深色换成近黑高对比配色（PRD v1.233 ①，`src/renderer/styles/tokens.css`，新 token `--composer-finish`，`gui/Chat.module.css` 的输入框用它）；GUI 模型菜单按系列分组（②，`modelFamilies` 在 `src/renderer/gui/model.ts`，菜单 `FamilyColumns` 在 `Composer.tsx`；e2e `gui-session.spec.ts` 加一例）已做完。
- 2026-11-23：手机会话页的表格不再错位、嵌套列表分层缩进（PRD v1.230 ①，`ios/Wavi/Views/Components.swift`）；富文本（②，`ios/Wavi/Views/Markdown.swift`，swift-markdown 解析；行内代码、文件路径 chip 点开只读文件页、任务列表、链接、代码块复制、表格单元格行内 Markdown 和右缘渐隐，新命令 `file`）已做完；手机对话页不再显示底部标签栏、不再画「未识别的条目」（`ios/Wavi/Views/SessionView.swift`、`ios/Wavi/Model/TranscriptGroups.swift`）；一轮折成「工作了」（③，`ios/Wavi/Model/TranscriptGroups.swift` 的 `.fold` / `.reply`、`SessionView.swift` 的 `FoldRow`；消息下面写时间和复制，复制图标换成桌面的 Copy）已做完；context 圆环（④，`ios/Wavi/Views/ContextSheet.swift`、`SessionView.swift` 会话设置那一行的右端；协议加 `RemoteSession.context` 和 `RemoteSessionList.usage`，Figma 104C）已做完：圆环平时画占用、离自动压缩点 20k 以内（不知道压缩点时 ≥ 80%）用 text/primary 并写百分比，点开 sheet 看 `172k / 200k`、压缩点刻度、这家 agent 的额度窗口，接近压缩时有「放进 /compact」（只放进输入框、不发送）。
- 2026-11-22：修复发给 Pi 的长消息一直停在输入框、不按回车（PRD §6.9）：Pi 把超过 10 行或 1000 字符的粘贴折叠成 `[paste #N +K lines]`，Wavi 只认正文开头，等到超时。`src/shared/send-protocol.ts` 新增 `OTHER_AGENT_PROFILES`（目前只有 Pi），Claude / Codex / 其余 agent 不变；`send-protocol.test.ts` 加 Pi 的阈值和占位符用例。
- 2026-11-23：手机新建会话 / 交给 agent 的卡片改用 `bgGrouped`（`ios/Wavi/Views/NewSessionView.swift`，Figma 103G：浅色 #ededed、深色 #222222）；原来是系统 Form 的默认行底色，浅色下白卡贴在白底上看不出来。
- 2026-11-22：手机看板的界面（PRD v1.229 ①②③④⑥，Figma 103 / 103′）：iOS 26 标签栏「会话 | 看板」，两个标签各有自己的导航栈（`ios/Wavi/App/WaviApp.swift`），看板顶部「进度 | GitHub」最后看的哪一页记在本机（`@AppStorage`）；只有看板 · 进度能横屏（`ios/Wavi/App/Orientation.swift`：AppDelegate 的 mask 加 `requestGeometryUpdate`，会话页、详情、配对、设置和 sheet 仍锁竖屏）。进度是桌面的状态分组（`ios/Wavi/Model/Board.swift`：`GROUP_ORDER` 的顺序、状态→`card-<tone>`、`checksText` 同桌面），竖屏一段一张卡、空闲默认收起，横屏五列等宽、整排可纵向滚动、每张卡带状态图标和固定三行（检查优先于摘要）；卡片颜色走 `Shared.json` 的 `card-*`。GitHub 是桌面的 F9 页（`BoardView.swift`：范围文字页签、按项目分 Issue / PR、`#n` / 标签 / 评审状态 / 检查 / 评论 / 处理中 · 会话、下拉刷新传 `force`），点行进详情（`GitHubItemView.swift`：正文 Markdown、PR 的分支 / `+N −M` / 检查、最新评论、在 GitHub 打开、交给 agent），交给 agent 用 `github-start` 的答案打开带任务模式的 `NewSessionView`（项目固定、新 worktree、分支和基于预填、任务可改、创建并发送带 `task`）；gh 没装 / 没登录（103H）和连不上 Mac 的 GitHub（103I，不缓存）各一张状态页，旧 Mac 的 `ok:false` 写「Mac 上的 Wavi 要更新」。超时：`github-board` 45 s、`github-detail` / `github-start` 60 s、带 `task` 的 `new-session` 75 s。`phone-assets.test.ts` 加 15 个 `card-*` 颜色和 7 个图标（重生成 `Shared.json`、`Assets.xcassets/Icons`）。单测 `WaviTests/BoardTests.swift`，截图 `WaviTests/BoardShots.swift` → `test-results/board/board-*.png`。还没在连着 Mac 的真机上走过。
- 2026-11-22：手机看板的 Mac 端和线格式（PRD v1.229 ⑤，F9 / F22；手机界面还没做）：`RemoteSession` 多三个可选字段 `checks`（这一轮的检查，`turnCheckView`，无话可说时不发）、`stat`（worktree 的 `+N −M`，两者都是 0 或未知时不发）、`github`（会话处理的 issue / PR）；新命令 `github-board`（每个项目一条，按会话列表顺序，用主进程 `listBoard` 的 1 分钟缓存，`force` 绕过；gh 答不了时只回 gh 的状态）、`github-detail`（`boardDetail`）、`github-start`（`boardDetail` → PR 再 `prStart` → `taskPrompt` / `itemTitle`，分支名按同仓库 PR 的 head（没被本地分支占用时）否则 `itemBranch`）；`new-session` 加可选 `task`，有它时 worktree 从 `startAt` 开始、建好后会话拿标题 / `titleSource` / `github` 和首条消息（桌面 `handTask` 抽到 `src/renderer/new-session/hand-task.ts`，两边共用；`startBranch` 进 `src/shared/github-board.ts`，`新建会话` 和主进程同一套起名规则）。Swift 只加线格式（`ios/Wavi/Model/Wire.swift`、`WireTests`），`REMOTE_PROTOCOL` 不变。单测 `remote.test.ts`、`model.test.ts`、`github-start.test.ts`、`wire-samples.test.ts`（样张重生成），e2e `remote-github.spec.ts`（假手机 + 假 gh：列表、详情、交给 agent、新会话的标题 / `github` / 首条消息；CLI agent 的任务在命令行上）。
- 2026-11-22：侧栏「更新」检查失败时写「无法检查更新」，不再误报「已是最新版本」（PRD v1.228）。
- 2026-11-20：F26 自动领取 GitHub issue 做完（PRD v1.242，Figma 102）：共享逻辑、main（轮询、写权限缓存、指派 + 👀、验收命令）、界面（设置 · 自动化「GitHub issue」、Git · 变更 的报告块和「批准」、看板 · GitHub 的「排队」、会话头「自动领取 #号」）和 e2e（假 gh、本地 bare 远程）都有了。只剩在 `meloer101/wavi-pr-loop-test` 上真实走一遍（要作者的 gh 账号）。见下面「F26」。
- 2026-11-20：官网分享封面换成新首屏的样子（Figma「官网·新风格探究‘」`OG · 分享封面 C · 英文` `1811:18007`：朱红底、`Run ALL coding agents on your Mac.`、协作句、GitHub「Open source · Totally free」、点阵翻花绳），导出成 `site/public/og-2.png`（2400×1260），删掉杂志封面 `og.png`；换文件名是为了让 X 等按图片地址缓存的卡片重新抓图，中英文两页仍是同一张。
- 2026-11-19：官网从翻页杂志换成滚动落地页（PRD v1.224，Figma「官网·新风格探究‘」frame O `1794:15463`）：一页一语言（英文 `/`、中文 `/zh/`），静态 HTML + CSS，页头 → 朱红首屏（`Run ALL coding agents on your Mac.`）→ 19 家 agent 条 → 01 Agents → 02 Board → 03 GitHub → 04 Windows + Appearance → FAQ → 下载与页脚合成一块；`site/src/components/Home.astro` 加 `home/` 下每段一个组件，文案在 `i18n.ts`，字体换成 DM Sans / Source Serif 4 Italic / JetBrains Mono / Noto Sans SC 的自托管子集，翻页脚本、杂志组件和图片删掉。
- 2026-11-19：手机的离线缓存和重连（PRD v1.220 ④，Figma 62B / 62F / 63B3，只做手机端）：`ios/Wavi/Store/Cache.swift` —— 会话列表带 Mac 发来的时刻、每个会话最近 200 条对话，写成 `Application Support/Wavi/Remote/<配对密钥摘要>/` 下的 JSON，首解锁后可读（后台唤醒还能连）、不进备份、1 s 防抖、写文件不在主线程；取消配对后整个目录删掉（Mac 说不认识这台手机时配对和缓存都留着，v1.223），Mac 的完整列表里没有的会话删掉它的对话。`AppModel` 冷启动先读它再连，连上后照旧用快照和 feed 替换，`watch` 打开会话时没连上就用缓存里的对话（62F），没有缓存时列表是 63B3。重连：`RemoteClient` 里新的 `Reconnect`（前台 1 秒、之后每 2 秒一次，连上并站住后从 1 开始；Mac 不认识这台手机、协议对不上或连开连断三次时 30 秒），网络变化和回到前台仍立即重连。测试 `WaviTests/CacheTests.swift`；截图 `test-results/offline/offline-{list,session}-{dark,light}.png`（`WaviTests/OfflineShots.swift`）
- 2026-11-19：手机答 GUI 提示的三处修正（审阅 20f8783..333efd2）：① 手机看到的 prompt id 改成 `<会话 id>:<驱动 id 的 sha256 前 22 位 base64url>`，主进程算（`src/main/remote/gui-prompts.ts`，`node:crypto`，`String(id)` 先转一遍），`src/shared` 只留 `PROMPT_ID` 的检查 —— 驱动 id 是 agent 给的任意值，截前 160 个字符会让同会话里前缀相同的两条撞在一起，按 UTF-16 截再 base64 又会让一段中文的 id 超过 400 字符、手机的每个回答都过不了校验；② 单测：共享 200 字符前缀的两条、300 个汉字、一串 emoji、数字 id，都给出不同且 `parsePhoneRequest` 收得下的 id；③ 灵动岛：只有计划在等时不再是「空闲」或什么都没有，而是和「等你处理」里不能回答的提示一样的等你确认卡片（计划的名字作 detail，没有按钮，点开进面板），`ActivityStateTests` 补一条
- 2026-11-19：手机上的计划确认面板（PRD v1.220 ①，Figma 100A / 100B，作者 2026-11-19 确认）：`ios/Wavi/Views/PromptSheet.swift` 的第三种面板，和权限、提问同一套部件 —— `Head` 写「等你确认计划」和已等时间，标题与计划正文在最多 60% 屏高的滚动区，三个整宽按钮从上到下「批准并自动接受编辑」（主）/「批准，编辑时问我」/「继续规划」，回答走 `PhoneCommand.plan` 到桌面计划卡片同一段代码；标题和正文按桌面 `planParts` 拆（`ios/Wavi/Model/Format.swift`，带 `FormatTests`），正文走 `MarkdownText`，文字都进了 String Catalog；不能回答时是同一句「知道了」，发不出去时是同一句 `Notice`。`AppModel` 不再滤掉计划 prompt；Live Activity 没有计划的样子（`activityState` 里滤掉，注释指向 100），回执和提问一样写「在这台手机上回答 · 计划：<名字>」。截图：`test-results/plan-sheet/plan-sheet-{short,long}-{dark,light}.png`，由 `WaviTests/PlanSheetShots` 在模拟器里把面板按系统的 sheet 呈现后画出来（仓库里没有替身 Mac）。顺带 `remotePromptId` 里把驱动的 id 编码（ACP / Pi 的 id 可以是带点、斜杠、空格的字符串），手机发回的 id 一定过得了 `parsePhoneRequest`
- 2026-11-19：手机答 GUI 会话提示的五处边界修正（审阅 84532bc..61d65fc）：① 手机看到的 prompt id 前面带会话 id（`remotePromptId`），Codex / ACP 各自的 request id 在两个会话里相同也不串（回给驱动的还是它自己的 id，`GuiPrompts` 按新 id 存）；② 手机 prompt 列表的两次重叠构建不再可能让旧的那次最后落地（`PromptPusher`，新的开始优先，相同列表不重发）；③ 按钮对应的选项不存在时回「这个请求没有这个选项」，不再说「已经在终端里处理了」；④ 提问要求每个问题都有答案（手机的面板本来就都发），问题文本去掉首尾空白后比对；⑤ 一轮结束不再重复推一份空的等待列表。单测 `gui-prompts.test.ts`、`prompt-push.test.ts`、`host.test.ts`、`remote.test.ts`（每条都先复现了旧行为），e2e `remote-gui.spec.ts`（两个假 Codex 会话同时问，答一个另一个还能答）；`ios/` 未改
- 2026-11-19：GUI 会话的计划确认也能在手机上答（PRD v1.220 ①，F22 v2 阶段 1 · Mac 端做完）：`RemotePrompt` 多了计划变体（plan 的 Markdown），新命令 `plan` 三个决定（继续规划 / 批准，编辑时问我 / 批准并自动接受编辑）走 `answerGuiPrompt`，同一个 `GuiAnswer`；Swift 只加了线格式，手机面板还是 Figma 100，在那之前手机把计划 prompt 滤掉、计划在 Mac 的卡片上答。e2e `remote-gui.spec.ts` 加两条（批准并自动接受编辑后模式变成接受编辑、Mac 的卡片 1 s 内收起；继续规划后仍在计划模式）。`src/shared/remote.ts`、`src/main/remote/gui-prompts.ts`、`src/main/remote/index.ts`、`src/shared/remote-wire-samples.json`、`ios/Wavi/Model/Wire.swift`、`ios/Wavi/Model/AppModel.swift`、`ios/WaviTests/WireTests.swift`
- 2026-11-19：手机上能答 GUI 会话的权限和提问（PRD v1.220 ①，F22 v2 阶段 1）：Mac 把驱动的 `GuiPrompt` 当手机的 prompt 推出去（`answerable: true`，不经 hook 挂起），手机的按钮换成同一个 `GuiAnswer` 走桌面卡片那段代码，先答的生效、另一端 1 s 内收起；拒绝可以带理由。计划确认还没做（要 `ios/` 那边先解开新的 prompt）。`src/main/remote/gui-prompts.ts`、`GuiHostDeps.prompts`、`src/main/gui/index.ts` 的 `setGuiPrompts` / `answerGuiPrompt` / `isGuiSession`、`src/main/remote/index.ts`；单测 `gui-prompts.test.ts`、`host.test.ts`、`remote.test.ts`，e2e `remote-gui.spec.ts`（Claude / Codex / ACP）。见下面「F22 v2」。
- 2026-11-18：Worktree 视图里能删的都能删，多选菜单不虚报（PRD v1.218 ①②③④；作者 2026-11-18 截图：「没有会话」剩 4 个，全选后右键「删除 4 个 worktree…」只得到「没有可以删除的：…」）：① Wavi 自己建的快照 worktree（`wavi run --base snapshot`，`commit-tree` 生成、天然不在任何分支上）不再被当成用户的孤立提交：`unreachableCommits` 改用 `git log --format=%an%x00%ae%x00%s`，作者名、作者邮箱、说明三者都等于 Wavi 快照提交的才算，数出来的才是「会丢的提交」；`GitWorktreeInfo` 新增 `snapshot`（分离 HEAD 且 HEAD 是快照提交），没有会话时归「可清理」，最后一个会话关闭时的删除不再给 `force`（原来传的是只给子模块用的 `true`，所以从来没成功过）。②「更多 › 删除 worktree…」唯一的阻碍是未提交改动时，确认框改成「丢弃未提交的改动并删除「<名字>」？」，列出会丢的文件（截到 480 字预算内，其余写「…还有 N 个」），按钮「丢弃并删除」，确认后 `git worktree remove --force`（`gitWorktrees.remove` 新增可选第四个参数 `discard`）；其他阻碍照旧拒绝，全部清理和多选删除从不传它。③ 多选后右键那一项的数量是实际会删的个数，一个都删不了时是置灰的「没有可以删除的」；按 ⌫ 时一个都删不了顶部只列放得下的几条原因（200 字预算），其余写「…还有 N 个」。`src/shared/git-worktrees.ts`（`parseUnreachableLog`、`snapshot`、快照提交的三个常量）、`src/main/worktree-create.ts`（`snapshotCommit` 用常量）、`src/main/git-worktrees.ts`（`unreachableCommits`、`details`、`removeWorktree` 的 `discard`）、`src/shared/ipc.ts` / `src/preload/index.ts`（`remove` 的可选第四个参数）、`renderer/panels/worktree/model.ts`（`groupOf`、`discardable`）、`actions.ts`（`deleteWorktreeInteractive` 的丢弃确认、`openPickedMenu` 的数量、`cleanUpInteractive` 的截短）、`renderer/state/session-actions.ts`（`closeSessionNow` 传 `false`）；单测 `src/shared/git-worktrees.test.ts`（解析器）、`src/main/git-worktrees.test.ts`（真实仓库：快照 worktree 列出 0 个不可达提交并能删、用户自己的脱离提交仍拒、快照上再叠一个用户提交、说明相同但作者不同、丢弃删除保留分支、`discard` 越不过锁定 / 主目录 / 脱离的用户提交 / 非字面量 `true`）、`renderer/panels/worktree/model.test.ts`（`groupOf`、`discardable`），e2e `worktree-panel.spec.ts`（快照 worktree 在可清理并被全部清理删掉、没有会话且只有未提交改动的 worktree 一次确认后丢弃并删除、多选菜单数实际会删的个数和置灰的「没有可以删除的」）、`dispatch.spec.ts`（快照子会话关闭后 worktree 文件夹消失）。第一轮复核后：① 快照提交的身份还包括 committer（`git commit --amend` 改掉它就不再算快照，那条提交是用户或 agent 的活）；`git log` 固定 `-c log.showSignature=false`，用户的 `log.showSignature=true` 加不进 `gpg:` 行。② 丢弃确认把 `{ count, files }`（确认框当时数到的、列出的）一起交给主进程；主进程重读未提交状态，和它不一致就返回新的 `changed` 拒绝，什么都不删，界面写「改动和确认时不一样了，没有删除，再点一次删除」；带丢弃时若有子模块，仍先返回 `submodules`，第二次确认后 `force` 和丢弃一起传。③ 丢弃清单按「项」计数（`dirtyCount` 可能多于 `dirtyFiles` 的 50 条，未跟踪文件夹算一项），放不下时写「…还有 N 个」；超过 100 字的路径只留最后 99 字，前面加 …；这个文件里每个确认框的 detail 都截到 480 字以内。单测补了主进程的这些行为（丢弃与确认时不一致、非法 payload、有子模块时仍要二次确认、amend 过的快照提交）和 model 的清单 helper，e2e 补了取消后改动还在、确认框 detail 不超过 500。真实 app 里还没看过；e2e 和单测之外，作者那 4 个 worktree 没有在原作者机器上重跑。
- 2026-11-18：Worktree 视图「可清理」里只放真能清掉的，只多出未跟踪符号链接的 worktree 能删（PRD v1.217 ①②；作者的真实仓库：7 个已合并 worktree 都列在可清理，点「全部清理」却得到「没有可以清理的：…（有 1 个未提交的改动）」×7，各自只有一个指向已断的 `node_modules` 的未跟踪链接）：① 未跟踪的符号链接不算未提交改动，不计入 `+N −M` 和未提交数；删除前 Wavi 再 `lstat` 一次，仍是工作区内的链接才 `unlink` 链接本身（从不碰目标、不用 `rm -r`），然后照常 `git worktree remove`；链接的父文件夹按真实路径（`realpath`）必须在这个 worktree 里，否则拒绝；之后若 git 拒绝或后面某个链接没能去掉，已去掉的链接按 `readlink` 的原样放回去（相对链接仍是相对的），`--force` 仍只给子模块；已跟踪的符号链接被改动、未跟踪文件夹（`dir/`）里的链接仍按未提交改动算，`lstat` 失败也算。②「可清理」= 没有会话、已合并或文件夹已不在，并且 `deleteBlocker` 为 null；会被拒绝的归到「没有会话」，行上照常写「已合并」。`src/main/git-worktrees.ts`（`dirtyState`、`unlinkUntrackedLinks`、`removeWorktree`）、`src/shared/git-worktrees.ts`（只改 `dirtyFiles` / `dirtyCount` 的注释）、`renderer/panels/worktree/model.ts`（`groupOf`、`buildRows`）；单测 `src/main/git-worktrees.test.ts`（真实仓库：只有未跟踪链接 / 断链接 / 链接加未跟踪文件 / 已跟踪链接被改动 / 未跟踪文件夹里的链接 / git 拒绝后链接复原 / 只删掉一部分后全部复原 / 相对链接复原 / 父文件夹在工作区外的链接被拒绝）、`renderer/panels/worktree/model.test.ts`，e2e `worktree-panel.spec.ts`（一个只有 `node_modules` 链接的已合并 worktree 可一键清理、目标文件夹和文件还在；一个有未跟踪文件的留在没有会话）。真实 app 里还没看过；作者那 7 个 worktree 没有在原作者机器上重跑。
- 2026-11-19：手机上拒绝时写理由（PRD v1.222）：Figma 101（`1762:8917`）出稿，待作者看；看过后实现手机面板，并让终端 Claude 的 hook 拒绝带上理由（`respondFromRemote`）。
- 2026-11-19：桌面 GUI 计划卡片的标题只写计划名，不再是「计划：<名字>」（PRD v1.221，同手机 Figma 100）：`renderer/gui/model.ts` `planParts`，单测 `model.test.ts`；e2e `gui-session.spec.ts`、`remote-gui.spec.ts` 通过。
- 2026-11-19：F22 v2 阶段 1 第一部分合入（PRD v1.220 ①）：手机回答 GUI 会话（Claude / Codex / ACP / Pi）的权限、提问和计划确认，手机端计划确认面板（Figma 100），灵动岛上只等计划的会话显示「等你确认」卡片。`src/main/remote/gui-prompts.ts`、`prompt-push.ts`、`src/main/gui/host.ts`、`ios/Wavi/Views/PromptSheet.swift`；`npm run check` 3945 通过，e2e `remote-gui` / `remote` / `gui-session` 56 通过，WaviTests 62 通过；已装到作者的 iPhone 17，真机上还没走过。还没做：阶段 1 的离线缓存和重连。
- 2026-11-19：F22 手机远程 v2「放进口袋也能管」定下（PRD v1.220）：阶段 1 GUI 会话的权限 / 提问 / 计划确认在手机上答、离线缓存和重连；阶段 2 经推送转发服务的通知和后台 Live Activity、TestFlight 外部测试。见下面「F22 v2」。
- 2026-11-18：Worktree 视图多选删除的两处修正（PRD v1.216 ②③④；作者合并后试用：点一行、按住 ⇧ 点另一行，没能删掉中间的）：① 清理 / 删除进行中 ⇧ / ⌘ 点击被静默忽略（作者的 26 个 worktree 清理了约 2 分钟），改为照样可以选，结束时只把这次删的行移出选区，进行中再按删除在顶部写「上一次删除还没结束」；② 进行中顶部那一行写进度「正在清理 3 / 26…」/「正在删除 3 / 26…」，原来整段时间没有任何显示；③ ⇧ 还按着时按 ⌫ 被忽略，改为放行（⌘ / ⌃ / ⌥ 和长按重复仍忽略）。`panels/worktree/actions.ts`、`WorktreeView.tsx`；e2e `worktree-panel.spec.ts`（清理进行中看到进度并能选中一行，⇧⌫ 删除）。作者遇到的是哪一处没有确认；真实 app 里还没看过。
- 2026-11-18：Worktree 视图「全部清理」在可清理的 worktree 多时点了没反应：确认框把每个 worktree 列一行，超过主进程对确认框文字的 500 字上限（`confirm-spec.ts`）时 IPC 抛错，没有确认框也没有提示（作者的仓库有 33 个已合并的 worktree）。确认框现在只列放得下的几行，其余写「…还有 N 个」，标题里的数量仍是全部；跳过的清单同样截短。`panels/worktree/model.ts` `fitLines`、`actions.ts` `listWithin`；单测 `model.test.ts`，e2e `worktree-panel.spec.ts`（12 个已合并的 worktree，修复前失败）。真实 app 里还没看过；多选删除另见同日「Worktree 视图 ⇧ / ⌘ 点击多选后一起删除」。
- 2026-11-18：Worktree 视图 ⇧ / ⌘ 点击多选后一起删除（PRD v1.216 ①②③④，Figma 99A `1701:80070` / 浅色 `1701:81005`）：手势同侧栏 v1.197，按面板显示顺序跨分组，没点过时 ⇧ 只选这一行，只有在这个视图里点过的行才算起点（跟着当前会话自动展开的行不算），主目录不能选、起点是它时从下面第一行算起；选中的行铺 `--bg-selected`（悬停时也是），有选中时展开的行收起，Esc、再单击一行、切换会话或项目、关掉面板都取消，删除进行中不能选；刷新后已不在列表里的行自动移出。在选中的行上右键只有「删除 N 个 worktree…」（右侧写 ⌫），焦点在面板里时 ⌫ / ⌦ 也一样；一次确认，规则同「全部清理」（只删没有会话的，有会话、未提交改动、被锁定、变基中、分离 HEAD 有提交不在分支上、git 检查失败、含子模块的跳过并写原因，从不 `--force`，分支保留）；确认标题里的数量是实际要删的个数（同「全部清理」，跳过的不算）。`panels/worktree/model.ts` `pickRows` / `listWithin`、`store.ts` 的 `selection` / `anchor`、`actions.ts` 的 `pickRow` / `deletePickedInteractive` / `openPickedMenu` 和 `cleanUpInteractive` 的 `'delete'` 措辞、`WorktreeView.tsx`、`WorktreeView.module.css`；单测 `model.test.ts`，e2e `worktree-panel.spec.ts`（3 个干净 + 1 个有未提交改动的没有会话 worktree），两种主题截图 `test-results/right-panel/99a-worktree-picked-{dark,light}.png`。真实 app 里还没看过；Figma 99A 的原图没打开过（这次会话里没有 Figma MCP），选中底色按侧栏 v1.197 的同一条规则写。
- 2026-11-18：链接版里 iOS 模拟器连不上（PRD v1.215）：serve-sim 的路径在链接版里指向 `Wavi.app` 里不存在的 `node_modules`，改为取它运行的 checkout 的（`src/main/simulator/helper.ts` `serveSimCliPath`，单测 `validate.test.ts`）。合并后要在主 checkout 跑 `npm run build` 并重启 Wavi 才生效；真实 app 里还没看过。
- 2026-11-18：Claude 会话的标题更早换成 agent 起的名字（PRD v1.214）：会话还没有 `ai-title` 时，prompt 后 1.5 / 3 / 4.5 / 6 / 8 / 12 / 20 s、Stop 后 0 / 3 / 8 s 读 transcript；原来第一轮比起名请求先结束时，首条消息要留到下一轮。`src/main/hooks/agent-title.ts`，单测 `agent-title.test.ts`。没有自己标题的 agent（Codex app-server、Pi、部分 ACP、其余 CLI）不变。
- 2026-11-18：F17 终端和 iOS 模拟器的入口挪进会话头「…」菜单最上面两项（PRD v1.213）：视图图标回到 4 个，打开的视图在菜单里带 ✓，「…」在它们显示时为 Active 底色；`terminal-panel.spec.ts`、`archive.spec.ts` 改成从菜单打开。
- 2026-11-18：官网的链接分享封面（X 等的大图卡片）：Figma「官网·时尚杂志风」section `OG · 分享封面`（9 个方向，作者选 F′ `1685:8788`，窗口按当前 app 重画成组件 `1684:8676`），导出成 `site/public/og.png`（2400×1260）；`Base.astro` 加 `og:image` / `twitter:card=summary_large_image` / `twitter:image`，中英文两页同一张；`astro.config.mjs` 在 Vercel 上用 `VERCEL_PROJECT_PRODUCTION_URL` 作 `site`，图片地址是绝对 URL。
- 2026-11-18：你的消息从输入框「递交」上屏（PRD v1.212，Figma 98 / 98′）：桌面 GUI 会话里输入框的字变成气泡、沿 `--motion-spring` 飞到落点，底色和头像随后淡入，上面的对话跟着同一条弹簧让位，落点随对话滚动；超过 6 行、只有图片、减少动态效果时在落点淡入；「回复」落定后才出现。`renderer/gui/Feed.tsx` `flyIn`、`model.ts` `flightOf` / `PendingSend.from`、`Composer.tsx`（起飞点、占位字）、`ChatPane.tsx`、`Chat.module.css` `.flyer`；手机 `Flight.swift`、`SessionView.swift` `FlyingCopy` / `SendingRow` / `UserBubble`、`Composer.swift`、`AppModel.launch`。单测 `model.test.ts`、iOS `FlightTests`；e2e `gui-session.spec.ts`「flies in from the composer」（0 / 120 / 380 ms 两种主题截图）。手机端没在连着 Mac 的真会话里看过动起来的样子。
- 2026-11-18：带快捷键的按钮标签始终居中（PRD v1.211）：`styles/base.css` 把带 `data-shortcut-hint` 的按钮排成 `1fr auto 1fr` 三列，左边是和快捷键同宽的空位；侧栏行标 `edge` 不参与，PromptStrip 的前置快捷键标 `lead`；e2e `settings.spec.ts` 量 设置 · 自动化「打开定时任务…」的标签离中心不到 1.5 px、悬停前后宽度相同。
- 2026-11-18：快捷键只在悬停时出现 + 设置 · 快捷键（PRD v1.210，Figma 97C′ / 97E）：侧栏和 24 处按钮上的快捷键标 `data-shortcut-hint`，`styles/base.css` 一条规则让它在按钮没被悬停、没有键盘焦点时透明（仍占位）；设置最后一项「快捷键」（`settings/ShortcutsPane.tsx`、`shortcut-list.ts`），7 组 43 条，单测 `shortcut-list.test.ts` 保证 `SHORTCUTS` / `FILE_SHORTCUTS` 都列上；e2e `settings.spec.ts`「shortcut hints show on hover only」。
- 2026-11-18：派出的会话跟派活方的权限走，leader 默认「自动」（PRD v1.209）：`src/shared/agent-launch.ts` `dispatcherPermission` / `childPermission`（子 agent 没有「自动」时用「完全访问」），`src/shared/dispatch.ts` `LEADER_PERMISSION` / `leaderLaunchArgs`（Claude `--permission-mode auto`，Codex 只读 profile + `approvals_reviewer="auto_review"`），`renderer/dispatch/handler.ts` `launch()` 给 GUI 子会话写 `guiPermission`、终端子会话加启动参数。单测 `dispatch.test.ts`、`handler.test.ts`。实测 auto 下 Claude leader 在 shell 里写文件被放行（PRD §6.14 v1.209）。待作者在 Wavi 里看：leader 的 TUI 是 auto mode、子会话按派活方的档启动。
- 2026-11-18：你的长消息默认折叠（PRD v1.208，Figma 96A / 96′）：桌面 GUI 会话超过 10 行只显示前 10 行、最后两行渐隐、气泡里「展开 / 收起」，点后按钮不动；手机会话页同样（8 行）。藏起不到 3 行时不折叠；展开状态按消息记在 store 里（桌面 `useGuiSessions.expanded`，手机 `AppModel.openMessages`），app 运行期间保留。`renderer/gui/Feed.tsx` `BubbleBody`、`model.ts` `foldsMessage`、`store.ts` `setMessageExpanded`、`Chat.module.css`；手机 `SessionView.swift` `UserText`。单测 `model.test.ts`、`store.test.ts`，iOS `LocalizationTests`；e2e `gui-session.spec.ts`。手机端只在测试宿主里渲染截图核对过，没在连着 Mac 的真会话里看过。
- 2026-11-18：取消 F17 新端口自动打开浏览器（PRD v1.207）：删掉 `auto-open.ts`、端口标签的等待高亮和设置 · Worktree 的开关；右侧栏关闭时网页先换成截图，和面板一起滑出，不再晚 460 ms 单独消失（`page-slot.ts`，e2e `browser-panel.spec.ts`「covers the well」）。
- 2026-11-18：实心玻璃下看板的状态卡片也画玻璃边缘（PRD v1.206，Figma 95A）：新 token `--tile-edge`（其他材质什么都不画），`overview/Overview.module.css` 的 `.card`。
- 2026-11-17：所有 agent 加「完全访问」（PRD v1.205）：GUI 模式菜单在最后加一档（Claude `bypassPermissions`、Codex `never` + 无沙箱、Pi 和 ACP 由 Wavi 全部放行），定时任务的终端会话按 agent 列它能设的档（`CLI_PERMISSIONS`），终端 Pi 的询问 / 接受编辑由独立的门控扩展 `resources/hooks/wavi-pi-gate.js` 在 Pi 的 TUI 里问（hook server 不可用时也加载）。没出 Figma 稿（当时账号是 View 席位）。单测 `agent-launch.test.ts`、`host.test.ts`（Codex 切回后沙箱恢复、Pi 完全访问不问）、`acp.test.ts`、`claude-stream.test.ts`、`codex-app-server.test.ts`、`launch.test.ts`、`session-settings.test.ts`、`hooks/pi-gate.test.ts`；e2e `gui-session.spec.ts`、`gui-pi.spec.ts`。待作者确认：真 Claude / Codex GUI 会话里切到完全访问后不再弹卡片，终端 Pi 的确认框。
- 2026-11-16：图标全应用换成 Hugeicons（含手机端），GUI 对话的运行行和正在跑的工具行：左边是那件事的图标（思考是大脑），文字从左到右亮起，不再用蓝色转圈（PRD v1.204，Figma 94′）。桌面的图标只从 `src/renderer/ui/icons.tsx` 取，`lucide-react` 移除；手机端 `Assets.xcassets/Icons` 由 `phone-assets.test.ts` 生成。手机端的运行行未扫光（未定）。
- 2026-11-16：窗口材质加第三项「实心玻璃」（PRD v1.203，Figma 93）：不透明，玻璃感只在边缘（卡片、菜单、sheet、同一个状态、主按钮、输入框），侧栏选中不走弹簧。`src/shared/settings.ts`（`'solid-glass'`、`isOpaqueMaterial`）、`renderer/appearance/map.ts`（`data-finish`）、`styles/tokens.css` 的 `[data-finish='glass']` 两组、新 token `--state-ring` / `--primary-finish` / `--field-finish`（IconButton、Segmented、MenuHost 和 14 条主按钮、13 条输入框的样式规则）；单元测试 + e2e `settings.spec.ts`。截图对过深浅两色；玻璃 / 实色和改动前逐像素对比只有转圈的状态图标和光标在变。没在作者的 Mac 上用过。
- 2026-11-16：GUI 对话的七处可视化（PRD v1.201，Figma 90）：文件引用可点和悬停看行、网页搜索结果和网页标题、代码块和 diff 着色（新依赖 lowlight）、测试结果、依赖栈帧折叠、「↓ 回到最新」、Claude 会话的回退（对话 / 代码 / 两者）和改过的消息切换版本。e2e `gui-session.spec.ts` 加 4 个；回退文件用真 Claude（Haiku）实测过 `rewind_files`，界面里只用假 Claude 测过。
- 2026-11-16：官网整合成五章（看板 / 合奏 / 多线程 / 交付 / 衣橱），产品画面换成 Figma 画的高保真窗口，派活单独一整个跨页（PRD v1.200，Figma W10）。`site/src/components/Magazine.astro`、`Plate.astro`、`i18n.ts`、`styles/site.css`，图在 `site/src/assets/magazine/{en,zh}-*.webp`，宋体子集按新文案重做。
- 2026-11-16：发送即上屏 + 运行行（PRD v1.199，Figma 91 / 91′）：桌面 GUI 会话发出的同一帧出现 agent 头像和运行行（正在跑的步骤或「思考中」+ 到 0.1 秒、逐位翻滚的用时），手机会话页同样；`renderer/gui/Feed.tsx` `RunLine`、`model.ts` `runRowOf` / `runClock`、`GuiState.busySince`，手机 `SessionView.swift` `RunLine`、`Format.swift` `runRow` / `runClock`；e2e `gui-session.spec.ts`，iOS `FormatTests`。
- 2026-11-15：看板浮层里的 GUI 会话显示它的聊天（可以直接回复），不再是一块空终端（PRD F9 / F23）。`overview/BorrowedTerminal.tsx` 对 GUI 会话画 `ChatPane`；e2e `gui-session.spec.ts`（同时把侧栏入口的名字从「总览」改成「看板」）。
- 2026-11-15：GUI 输入框的模式、快速、Ultracode 合成一个按钮（PRD v1.195，Figma 78）：按钮写当前档，快速 / Ultracode 开着时档名后各一个标记；菜单里分隔线下是两行开关，只列 agent 支持的，点开关菜单不关。
- 2026-11-15：设置 · 额度 统计去掉多余的线：四个数字之间不再有竖线，只靠留白分开；还没有记录的月份 / 日期不再画空框，只留下面的标签；柱状图去掉中间那条参考线和它的刻度，只留顶线和底线（热力图的空格子没动；Figma 69″ 未同步）。
- 2026-11-15：侧栏「定时任务」挪到上方「看板」下面，「额度」挪回底部「设置」上方（PRD v1.194）。
- 2026-11-15：英文版（PRD v1.193，Figma 89 / 89′）：设置 · 外观 · 语言（跟随系统 / 中文 / English），桌面全部界面文字、菜单、对话框、通知、发给 agent 和写进 PR 的文字都有英文；macOS 权限弹窗按系统语言；iPhone 跟随它给 Wavi 设的语言（String Catalog）。待作者定：Mac 生成后发给手机的文字（当前动作、出口步骤、错误）现在用 Mac 的语言。
- 2026-11-15：PR 评论的回复和关闭 issue 交给 agent（PRD v1.192）：「让 <agent> 处理」请 agent 推送后在 thread 下回复、resolve；自动修复由 Wavi 推送后再请 agent 回复；GitHub 页签交 issue 时请 agent 写「Closes #N」，交 PR 时推送后回复 thread；本地 squash 说明保留关闭关键字行。`src/shared/pull-requests.ts`（`prThreadsPrompt`、`threadRepliesPrompt`、`threadReplyRules`）、`src/shared/github-board.ts`、`src/shared/git-merge.ts`、`src/renderer/pull-requests/auto-fix.ts`；单元测试。没在真实 GitHub 上跑过：`addPullRequestReviewThreadReply` / `resolveReviewThread` 的命令、各 agent 能否联网跑 gh（Claude Code、Codex 和其余 agent）都还没实测。
- 2026-11-14：侧栏 ⇧ / ⌘ 点击多选会话，右键「关闭 N 个会话」或按 ⌫ 一次确认后关掉（PRD v1.197，issue #6）。`src/renderer/sidebar/model.ts` 的 `pickSessions`、`session-actions.ts` 的 `closeSessionsInteractive`；单元测试 `sidebar/model.test.ts`，e2e `sidebar-projects.spec.ts`。没有 Figma 稿，选中行用现有的 `--bg-selected`；没在作者的 Mac 上用过。
- 2026-11-14：「总览」改名「看板」，只留看板一种排法、叫「进度」，新增「GitHub」页签（PRD v1.184，Figma 77）：每个项目打开的 issue 和 PR（全部 / 指派给我 / 我创建的 / 请我审阅），点开看正文、评论、PR 的分支和检查，「交给 agent」在新建会话面板里预填任务并「创建并发送」；PR 的 worktree 接在 PR 分支上（fork 的拉到 `refs/wavi/pull/<号>`），会话记下它处理的 issue / PR。列表视图、原地展开终端和列表才有的 todo / context / PR / 冲突雷达列去掉。`src/shared/github-board.ts`、`src/main/github-board.ts`、`src/renderer/overview/GitHub*`；单元测试 + e2e `github-board.spec.ts`（假 gh）。没在真实 GitHub 上跑过；PR 交给 agent 只有单元测试（主进程拉 PR 头），e2e 没走。同日按 Figma 77′（unslop）改了 GitHub 页签：行尾固定成列、范围改文字页签、颜色只留给要你处理和失败的、详情浮层跟内容高。
- 2026-11-14：出口区改成三个节点（PRD v1.191，Figma 87⁗）：提交 → 合并（本地 squash，说明 = 会话标题 + 各提交标题，不推送、不审阅）/ 创建 PR → 推送（先拉取，推送前审阅只看远程没有的提交，P0 / P1 停下给「让 <agent> 修 / 照样推送」）→ 归档，一次只亮一个主按钮；项目主目录检出基线（路径 ①）能提交和推送基线；归档在基线推送后或 PR 合并 / 关闭后，「合并后自动归档」是一个订阅者；「合并前审阅」去掉；⇧⌘M 执行主按钮，菜单项改名「Git 下一步」；合并面板去掉推送、删除 worktree 两个开关和审阅。e2e：`ship-chain`、`pull-requests`、`merge-chain`、`remote-exits`、`worktree-panel`、`git-panel`、`settings`、`menu-keys` 按新流程改写并通过（含审阅停下、推送前拉取 origin/main、路径 ①），两种主题截图。没做：手机上的「提交」（iOS 端）、iOS 读 `reviewStop` 显示审阅停下、⌘K 里「继续 / 中止」的图标、Worktree 视图的「合并到 <base>…」按钮仍总写 ⇧⌘M（⇧⌘M 已改为执行主按钮）；手机的归档在本地合并后、基线推送前不挡（Mac 上挡「先推送 <base>」）。
- 2026-11-14：本地合并面板去掉「合并方式」一行，一律 squash（PRD v1.190）。依据是竞品里能本地合并的 Paseo、Vibe Kanban 都只用一种方式。PR 合并面板和出口 A 不变。
- 2026-11-14：用户自己上传背景图片（PRD v1.189，Figma 86）：设置 · 外观 · 背景图片（选择图片… / 更换… / 移除、模糊），图铺在整窗最底层、一层底下面，全屏代替光场，实色不画；主进程按内容哈希存进 `<userData>/backgrounds/`，经 `wavi-bg:` 读。单测 + `e2e/background-image.spec.ts`。
- 2026-11-14：Worktree 视图减负（PRD v1.188，Figma 85B″）：每个 worktree 一行——状态 · 会话名 · agent 标志和分支 · 未提交 / 领先 / 冲突三个固定列；去掉路径、落后数、选中行的 kv 表和端口段，选中行只列冲突和文件；冲突雷达图标换八角形感叹号 octagon-alert（看板浮层同步）。e2e `worktree-panel.spec.ts`、`conflict-radar.spec.ts` 和两种主题截图核对过；没在作者的真实仓库上看过。
- 2026-11-14：「总览」改名「看板」，只留看板一种排法、叫「进度」，新增「GitHub」页签（PRD v1.184，Figma 77）：每个项目打开的 issue 和 PR（全部 / 指派给我 / 我创建的 / 请我审阅），点开看正文、评论、PR 的分支和检查，「交给 agent」在新建会话面板里预填任务并「创建并发送」；PR 的 worktree 接在 PR 分支上（fork 的拉到 `refs/wavi/pull/<号>`），会话记下它处理的 issue / PR。列表视图、原地展开终端和列表才有的 todo / context / PR / 冲突雷达列去掉。`src/shared/github-board.ts`、`src/main/github-board.ts`、`src/renderer/overview/GitHub*`；单元测试 + e2e `github-board.spec.ts`（假 gh）。没在真实 GitHub 上跑过；PR 交给 agent 只有单元测试（主进程拉 PR 头），e2e 没走。同日按 Figma 77′（unslop）改了 GitHub 页签：行尾固定成列、范围改文字页签、颜色只留给要你处理和失败的、详情浮层跟内容高。同日修复 issue #7：看板浮层里半透明终端四周的边距露出一圈看板、和终端底色不一样（借用的终端没带上主区域的边距着色规则，`BorrowedTerminal.module.css` 补上，e2e `overview.spec.ts` 断言）。随后作者定浮层窗口改玻璃底（PRD v1.185）：背景磨砂 + 窗口底层色调，不再透出看板（`SessionOverlay.module.css`）。同日修复：「进度 / GitHub」页签点不动——看板顶栏是窗口拖拽区，免拖拽规则只放行 `radiogroup`，页签改成 `tablist` 后点击被系统当成拖窗口（`Overview.module.css` 补上 `[role='tablist']`；e2e 的合成点击不经过拖拽区，测不到）。
- 2026-11-14：一层底（PRD v1.183，Figma 84A）：侧栏那层色调铺满整个窗口（侧栏、卡片之间的缝、四周留边），在每张卡片处挖空，卡片按自己的不透明度浮在上面；设置 · 外观的小窗口预览同样画法。e2e 核对了底层的不透明度和挖洞的位置；玻璃上的实际效果还没在作者的 Mac 上看过。
- 2026-11-14：CLI 会话的 agent teams（PRD v1.182，Figma 83″B / 83′C / 82′F）：lead 终端下面的队伍条，展开是按时间的泳道（谁在干活、谁给谁发了消息）；侧栏 lead 下面列队友，队友不再被当成 subagent 删掉。数据来自 hooks（2.1.325 实测）；GUI 会话没有队伍（`claude -p` 不起队友）。没在作者的 Mac 上跑过真实队伍。
- 2026-11-14：侧栏派活树换成弯线，等你点开始的会话先以虚线行挂在派活方下面（PRD v1.181，Figma 83B / 83B′）。接管的等开始行等 leader 分支合进来再加。
- 2026-11-14：右侧栏 · 文件 按文件类型显示图标（PRD v1.180，Figma 72A / 72A′）：material-icon-theme 的 136 个图标，色度 × 0.65；文件夹不变，浅色主题下黑白标志换 `_light` 版。深色、浅色都截图对照过 72A / 72A′。
- 2026-11-14：不透明度只留终端、对话两个（PRD v1.179）：最低 20%、默认 85%；终端页、对话页的预览垫上光场，拖动时看得到变化；去掉窗口底层不透明度，侧栏比当前会话的卡片厚 10%，右侧面板、总览、欢迎页跟卡片一样。全屏和真机上的效果还没在作者的 Mac 上看过。
- 2026-11-13：会话下方的卡片（出错、计划、派活确认等 8 种）放进各自的 pane（PRD v1.178，Figma 80A / 80B′ / 80C）：终端会话和卡片同宽、隔 6，GUI 会话进对话列、和输入框同宽，分屏只在自己那格下面。
- 2026-11-13：GUI 输入框的底色改成叠在卡片上的半透明色（PRD v1.177，Figma 79B / 79B″）：玻璃材质、对话半透明时不再是一块不透明的黑底；卡片不透明和实色材质时和原来一样。
- 2026-11-12：F17 右侧栏加「终端」和「iOS 模拟器」（PRD v1.176，Figma 76）：终端是当前 worktree 的 shell，多个 tab、重载和重启后接回；模拟器用 serve-sim 画面和输入，可点按、滚动、打字、主屏幕、旋转、选设备和启动设备。会话头 6 个图标，默认 480 宽时额度收起。打包后的 app（`npm run dist:dir`，Developer ID 签名、hardened runtime，未公证）里 helper 从 `app.asar.unpacked` 跑起来，点按、旋转、退出不留进程都验过。还没测：公证后的下载版、Xcode 27 的 Device Hub 路径、横屏 app 的画面方向。
- 2026-11-10：架构评估的修复：Git 视图和后台审阅的 IPC 只接受 workspace 目录；token 检查也算 `rgb()` 等颜色函数；自动修复和建 worktree 的 4 处静默失败改成记日志；「这家 CLI 能做什么」收进 `agents.ts`（PRD v1.169：批量操作对每家 agent 生效、⌘O 启动最近用过的 agent）；renderer 分层规则（ui/styles → state → 功能 → app-shell，现有 33 处列入基线只减不增）；手机与 Mac 的消息契约测试
- 2026-11-11：窗口材质合并成「玻璃」和「实色」两项，底层不透明度只剩一个值、默认 30%（PRD v1.174，Figma 66′）：旧设置自动迁移。还没在作者的真机上确认默认 30%，也没在 macOS 26 以前的系统上试过。
- 2026-11-11：F25 Ultracode（PRD v1.173，Figma 74）：GUI 输入框里用户自己打开的 Ultracode 开关（不记住、续上后是关的）；Workflow 调用画成运行卡（确认、phase 进度、token、停止、五种结束状态）；侧栏会话下一行 workflow 和它的 phase；workflow 在后台跑时会话仍是运行中；终端 Claude 的会话头读出 Ultracode。`src/shared/workflow-run.ts`、`src/main/hooks/workflows.ts`、`src/main/gui/claude-stream.ts`、`src/renderer/gui/WorkflowCard.tsx`；单元测试 + e2e `gui-workflow.spec.ts`（假 Claude）。没在真 CLI 上跑过（要花额度，待作者同意）；其余 agent 和手机端没做。
- 2026-11-11：卡片离窗口的上、下、右边各留 6，红绿灯和侧栏顶行下移 6（PRD v1.172，Figma 75A）：卡片所有的角统一圆角 10，去掉落在窗口角上的 16；侧栏收起时左边也留 6；全屏也留 6（作者没说，待确认）。
- 2026-11-11：合入链路 v2 三轮审阅修复（PRD v1.170 变更记录 ⑩ ⑪，§6.19）：有 upstream 配置就算推送过；基线推到基线自己的远程；同步 / 拉取只 fetch 要用的 ref；中止 会丢东西时先确认；Wavi 跑的 git 固定参数、一律英文输出；勾选在运行中锁住；运行重载后不重复提交（出口 A 也是）；交给 agent 的文字以「（来自 Wavi）」开头、审阅不算它们；同步写它实际用的 ref；失败按主进程留下的全部输出分类（stderr 留末尾 8 KiB）；Figma 73 补了 73K1–73K9。没在真实 GitHub 上跑过。见「进行中：多 agent」的「合入链路 v2」。
- 2026-11-10：合入链路 v2（PRD v1.170，Figma 73 `1150:53245`，待作者确认）：Git · 变更 的状态行写卡在哪、主按钮是下一步，⋯ 列全部操作和挡住的原因；新增提交…（勾选文件）、同步 <base>、拉取、推送、继续 / 中止；git / gh 失败说人话并只给一个往下走的按钮；只有 github.com 和 gh 登录过的主机算 GitHub；PR 查询失败写 `查询失败`；文件「已看」标记；全部合并后「归档…」；⌘K 的 Git 组；内置审阅带上用户在会话里提的要求。见「进行中：多 agent」的「合入链路 v2」。
- 2026-11-10：GUI 对话里发出的图片留在你的消息上（PRD v1.169，Figma 71A）：气泡上方 64 的缩略图；Claude / Pi / Codex 的图片字节由主进程存成附件目录里的文件，重开 app、续上会话后照样显示。
- 2026-11-09：GUI 对话里连续的工具调用收成一行摘要（PRD v1.168，Figma 70′B / 70C）：「读取了 2 个文件，运行了 1 条命令 ›」，点开看每一行；agent 的文字、子 agent、派活图、等你确认的调用不收。
- 2026-11-09：设置 · 额度 加 token 统计（PRD v1.167，Figma 69″）：周 / 月 / 年 / 全部的 token、API 等价、会话、连续天数，每天或每月的柱、过去一年的热力图、按 agent / 模型 / 项目 / 小时的份额；只读本机日志（Claude、Codex、OpenCode、Pi、Grok），每家标自己的起点，Wavi 不另存。
- 2026-11-09：GUI 派活方的对话里画出派活（PRD v1.166，Figma 68′）：`wavi run` 的位置是扇出图（也是确认），输入框上方是派活条，派活报告是报告卡、不再是用户气泡。
- 2026-11-09：GUI 会话的 context 圆环有数了（PRD v1.164）：Claude、Codex、ACP、Pi 的 GUI 会话各自从协议里报 context 用量，点圆环能看到 context 一行。
- 2026-11-09：`wavi run` 派出的子会话也能开成 GUI（PRD v1.163）：派活方是 GUI、子会话的 agent 能跑 GUI 时默认开 GUI，`--ui gui|cli` 指定。
- 2026-11-08：F17 新端口自动打开浏览器（PRD v1.162）：当前 worktree 出现新的监听端口时，右侧栏切到浏览器并打开它；其他 worktree 的端口标签变亮，切过去再开；设置 · Worktree 可关，默认开。
- 2026-11-08：手机新建的会话一律是 GUI 会话（agent 有 GUI 时），手机打开的会话算看过、重启后没接上的会启动（PRD v1.161）：手机上的模型、思考程度、模式从建好起就能用按钮改。新建时在智能体下面选模型（Figma 第 67 节），进会话后改思考程度和模式（会话设置里「权限」改叫「模式」）。分支 claude/ios-model-effort-selection-48b92b。
- 2026-11-08：Pi 的 GUI 会话直接用 `pi --mode rpc`（PRD v1.158），不用装 pi-acp；模型和推理强度换了就在同一会话上重启 Pi，不写 Pi 的全局配置；模式只有询问 / 接受编辑。分支 claude/pi-rpc-driver-74ad0b（基于 jacoy/gui-composer-65）。
- 2026-11-07：手机会话页加两边头像、Markdown 表格和会话设置（PRD v1.144）：在手机上改模型、思考程度、权限，只改这个会话；GUI 会话全部 agent 都能改，终端里目前是 Claude。
- 2026-11-07：iPhone App 按 Figma「手机 · iOS」第 59–63 节改完（PRD v1.143）：新的设计 token 和 Dynamic Type，连接失败时写清原因（Mac 睡了、Wavi 没开、Tailscale 没开、版本不配），对话里工具调用合成一句、一轮结束有改动汇总、回答过的留回执，Live Activity 加汇总行和「已过期」。
- 2026-11-07：窗口材质加回「实色」（PRD v1.139，Figma 57）：不透明的窗口，深色、浅色都不再是纯黑 / 纯白，对比从 17–19:1 降到 11–13:1。
- 2026-11-06：架构审阅（4 个分片 review + 1 次独立核实，30 条里 21 条属实、9 条部分属实），按 8 批修复，见「进行中：架构审阅修复」。批次 1 合进 main：GUI「总是允许」不再写 `~/.claude/settings.json`、不再切换模式；reattach 之后重启的终端有输出、能输入；6 s 空闲标题自愈只对 Claude；关掉合并面板能停下正在跑的测试脚本，测试和归档脚本互不打断；rc 文件里有后台任务时登录 shell 的 PATH 照样读得到；后台审阅能认出中文文件名。每条都有修复前失败的回归测试。
- 2026-11-05：主区贴边（PRD v1.135，Figma 55）：卡片贴住窗口的上、右、下边，会话头进卡片，终端超过一屏后滚到会话头下面并渐进模糊。
- 2026-11-05：侧栏可以按状态聚合（PRD v1.131，Figma 53C 选定）：标题栏「会话分组」按钮切换项目 / 状态，按状态时 等你处理 → 出错 → 已完成 → 运行中 → 空闲 → 已退出，组可折叠，选择和折叠都保存；单元测试 `sidebar/model.test.ts`、`workspace-file.test.ts`，e2e `sidebar-projects.spec.ts`（切换、换组、折叠、重启后还在）。深色主题只在 e2e 截图里看过（窗口底是浅色玻璃），还没在作者机器上用。
- 2026-11-05：新增 F23 GUI 会话（PRD v1.125）：新建时选 CLI 或 GUI、之后不切换；Claude 走 `-p` stream-json + `CLAUDE_CODE_ENTRYPOINT=wavi`，Codex 走 app-server，其余 16 家走 ACP（Crush 只能 CLI），进程归守护进程。调研、Figma 49″、协议实测（§6.17）做完；jacoy/remote-phone 合进 main。代码已在 jacoy/gui-sessions：三块并行实现合并、e2e 通过，待独立 review 和真 agent 冒烟。
- 2026-11-01：新增 F22 手机远程（PRD v1.112）：iPhone 上用 GUI 操作本机会话，Expo React Native + Tailscale / 局域网，Mac 上 Wavi 开着。P0 实测完（§6.16）：transcript 能画对话但文字一块写完才写入；挂起 PermissionRequest 能从外部允许、拒绝和回答 AskUserQuestion；PNG / JPEG 路径变成图片、HEIC 不会，要先转 JPEG。真机连接没测（Tailscale 未开）。Figma 第 45 节作者已确认；P2 Mac 端已完成（PRD v1.113）；手机端换成原生 SwiftUI（`ios/`，PRD v1.119），真机经局域网和 Tailscale 都连上了；灵动岛和锁屏卡片做完（App 前台时更新），蓝牙、APNs 还没做。
- 2026-11-01：F21 重做落地（PRD v1.111）：`wavi` 命令代替 MCP，19 家 CLI 都能派活和被派；回报三档（Claude 收件箱 / `codex queue` / Pi 扩展；Gemini、Qwen、Grok、Crush、Goose、OpenCode 没人打字时由发消息链路送；其余进「送进去」条）；最多两层、只确认第一层；子会话 `wavi report` + Wavi 兜底；`--base snapshot`；报告送进去时子会话不提醒；侧栏第二层和模型（44B）。e2e `dispatch.spec.ts` 重写（9 个，真实链路）；独立 code review 的 12 条里修了 10 条（Codex `developer_instructions` 覆盖用户配置、token 同用户可读两条待作者定）。真 agent 跑过：Claude、Grok 都会自己读 `wavi --skill` 派活、收报告后自己核对；Codex 因服务商 503 只验证了启动和兜底报告。OpenCode 的 `prompt_async` 仍未测。
- 2026-10-31：agent 自带的 subagent 显示在侧栏（PRD v1.110，Figma 44B 选定）：Claude 会话里跑着的 subagent 单独成一行挂在会话下（状态 · 任务 · 模型），等你处理的那个单独标出，结束就消失。main 的 `src/main/hooks/subagents.ts` 读 `subagents/agent-<id>.meta.json`，renderer 经 session-meta 交给侧栏（`SubagentRow`）；`subagents.test.ts`、`model.test.ts`、`controller.test.ts`，e2e `session-meta.spec.ts` 走真实 hook 链路。Codex 等实测。
- 2026-10-31：调用树也显示 agent 自己开的子 agent（PRD v1.109，参照 yetone/magpie 读各家文件的做法）：Claude 2.1.316 的子 agent 文件格式已实测（53 个 meta）；Codex `spawn_agent` 因服务商 503 没测成；Figma 第 44 节已出稿（44B 单独成行 / 44C 收进第二行），待作者选定。
- 2026-10-31：应用和官网的动效按 emilkowalski/skills（`improve-animations` 审计）打磨（PRD v1.108）：应用改 `--ease-out` 曲线、菜单和弹出层从触发处长出（`originToward`，`menu-model.test.ts`）、子菜单不重放、设置弹窗入场、图标按钮按压、转圈统一、减少动态效果只去位移且抽屉不再挡终端重排；官网改通知离场缓动、去掉 `scale(0)`、按钮按压、hero 新提交行和激光线只用 transform、宋体跟随和侧栏聚焦的变量不再整树继承、结尾画布 DPR 和帧步长、去掉导航 hover 乱码、减少动态效果保留颜色反馈。侧栏水滴未动。
- 2026-10-31：三级字提亮、标题降到 Medium、导航行 32 高（PRD v1.107，用 unslop skill 审计主界面后的轻度打磨）：深色 `--text-tertiary` #6b6b6b → #808080，`--text-title-m` / `--text-title-l` 600 → 500，`--tracking-title-m` −0.1 → 0，`NavItem` 和设置导航 30 → 32，「复制安装命令」改二级字。Figma 的 variable、Title 样式、NavItem 组件和 34Q / 34R / 11v2-A / 13B2 / 15A / 15G / 36E / 36F 同步改了。浅色三级字 #808080 在白底上 3.9:1，没动。
- 2026-10-30：出口预检少跑 gh 和 git（代码审核）：合并方式查询失败或没有可用结果时也缓存 1 分钟，不再每次 git 变化都调 `gh api graphql`；`workInBase` 和其余预检并行（`src/main/ship.ts`，`ship.test.ts`）。PRD §6 记下按内容判断已合并的冲突边界。
- 2026-10-30：修代码审核的两处问题（PRD v1.106）：squash 后分支已推送过（有 upstream 或远程同名分支）时不移到 squash 提交上，免得和远程分叉（`moveBranchTo`，`git-merge.test.ts`）；分支同步遇到分离 HEAD 不再把短提交号写进 worktree 记录（`branchesOf`，`model.test.ts`），归档恢复不会新建以短提交号命名的分支。
- 2026-10-30：B27「合并到 main 并推送」的合并方式跟随仓库（PRD v1.105）进行中：已完成主进程和共享层——出口预检带回 GitHub 仓库允许的合并方式和默认方式（`repoMergeMethods` / `REPO_MERGE_QUERY`，`src/main/ship.ts` 的 `repoMergeSettings()`），squash 后分支移到 squash 提交上（`reset --keep`），rebase 不再被未跟踪文件挡住；`git-merge.test.ts`、`ship.test.ts`（三种方式各合并并推送一次、squash 后不能再合并）、`pull-requests.test.ts`。Figma 第 43 节（`688:32000`）画了「合并方式」一行的状态，等作者定稿后再做渲染层（出口区「合并方式」、记住的方式、自动修复和合并面板用同一个解析结果、步骤标签）。
- 2026-10-30：F21 重做的实测做完 5 项（PRD v1.104）：`wavi` 改为用文件和 Wavi 通信（Codex 默认沙箱拦 unix socket），Pi 能走原生通道；OpenCode 没装、未测。
- 2026-10-30：F21 派活与回报定下重做方案（PRD v1.103）：调研了 17 个同类产品、13 家 CLI 的原生能力和用户 issue；还没实测、没出 Figma、没写代码，见第三批「F21 重做」。
- 2026-10-30：修 B26：Git · 图谱一个提交上有多个 ref 胶囊、右侧栏变窄时，胶囊不再一起缩成只剩图标的小框；放不下的整个隐藏，留下的保持完整，提交说明紧跟其后。静态页用真实 CSS 在 330–1800 宽来回切实测；还没在 app 里看过。
- 2026-10-30：修 B25（PRD v1.101）：squash 合并到 main 之后，Git · 变更底部不再出「合并到 main 并推送」「创建 PR」，再合并一次也被主进程挡住，不会让 agent 重写提交说明、不会往 main 写空提交。`workInBase`（`src/main/git-merge.ts`）+ 预检的 `merged`；`ship.test.ts`（合并两次，第二次被挡、main 和 origin 不动）、`exit-model.test.ts`。
- 2026-10-30：全屏时侧栏和会话头的字不再分灰度（PRD v1.102，Figma 42C）：全部主色、次要的字小一号（作者看过后去掉了稿里的暗晕），会话头和侧栏顶栏从 44 收到 36（窗口和全屏一致，红绿灯下移到 y=11），卡片下沿和侧栏「设置」一行的下沿对齐（离底边 12），修「全屏 + 深色 + 湖岸背景时文字看不清」。构建版全屏截图核对过深色湖岸、浅色夜火；额度条没有数据，没截到。
- 2026-10-30：全屏程序自己铺的底色延伸到终端内边距（PRD v1.100）：Grok 这类给每个格子填色的 TUI 不再被一圈主题底色围着；四条边颜色不一致、或有默认背景时保持主题色。`edge-fill.ts` + 单测；app 内实测深色 / 半透明 / 浅色和真实 grok，内边距、右侧余量与格子同色，退出后恢复。顺带修 B24（常驻滚动条时终端右边的原生轨道）。
- 2026-10-30：修复 v0.12.0 侧栏主目录会话没有第三行（分支）：主目录的 worktree 记录从 M1 起分支一直是空的。现在启动、加项目 / worktree、窗口获得焦点、git 的 worktree / 分支文件变化时读一次 `git worktree list`，把分支写回记录，会话头也显示主目录的分支；总览主目录仍只写项目名。仓库 watch 改成窗口内计数，Worktree 视图关掉不再停掉侧栏的同步。e2e `branch-sync.spec.ts`（启动显示 main、`git switch` 后跟着变、开关 Worktree 视图后仍跟着变）。
- 2026-10-29：hook 的 `tool_input` / `tool_response` 在守护进程转发前裁掉（Read 的整份文件、Bash 的整段输出、Write / Edit 的文件内容不再和终端输出挤同一条 socket），守护进程 socket 的分行改成线性（见 D1）。
- 2026-10-29：派活确认不再盖住窗口：派活会话变“等你处理”，确认条在它的终端下方；侧栏子会话用细线连到派活会话（PRD v1.99，Figma 40）。还没在作者的机器上用真 agent 派过。
- 2026-10-29：**启动画面和欢迎页入场**（PRD v1.98，Figma 39G–39J）：点开应用不再先黑一下，第一帧就有卡片，细点聚成标志；欢迎页的标志转正、向左滑并带出问候语。首次可交互在测量噪声内（新旧交替测三轮，中位数 307 / 305 / 254 → 299 / 331 / 271 ms），首帧 328–384 → 140–176 ms。还没在作者的机器和打包后的 app 上看过。
- 2026-10-29：全屏时外壳自带光场（配色取自作者的配图底托，10 种 + 自动），设置 · 外观 加「全屏背景」（PRD v1.97，Figma 38）。副窗口全屏还没接。
- 2026-10-29：修复启动后液态玻璃不透、切一次主题才透出来：等窗口显示后再挂玻璃（PRD §5）。还没在作者的机器上确认。
- 2026-10-29：分屏时每一格的会话下面各有一块水滴，新开一格滴下来、关掉收缩消失、换会话流过去（PRD v1.96，Figma 37B）；只在别的窗口显示的会话仍是 1px 描边。
- 2026-10-29：选中会话是一块在行间流动的「水滴」玻璃（两根弹簧，拉长、压扁再回弹，PRD v1.94，Figma 37）；外壳在 macOS 26 上换成系统的 Liquid Glass（`NSGlassEffectView`，PRD v1.95），水滴的宽度和会话行对齐。还没在打包后的 app（`npm run build` / dist）里验证 `.node` 能从 asar 外加载。
- 2026-10-29：侧栏底部加「更新」（版本号和检查更新的小浮窗），设置去掉「关于」页，设置各页内容居中（PRD v1.93，Figma 36E–36I）。
- 2026-10-29：设置 · 智能体 每家前面加单色黑白标志，名字和安装命令从标志之后开始；「复制安装命令」的文字和版本、状态右对齐（PRD v1.92，Figma 35A / 35B）。
- 2026-10-29：**侧栏会话行和项目头重排**（PRD v1.91，Figma 34P–34R）：图形都在左边一列、文字从同一条线起；会话一行一件事（标题 · 时间 / 在做什么 / 分支 · agent 标志），没内容的行不画，侧栏不再写 `+N −M`，项目头只在折叠时写数量；StatusGlyph 换成 L3（弧、点、勾、三角、环、短横）；agent 标志改单色黑白。e2e 全量 273 个通过，测量：文字线 40、图形中心 24、时间和标志右边 16（侧栏 204 / 264）。
- 2026-10-29：设置 · 额度 的 agent 图标改到「额度」「提醒」的左边线上，名字和窗口名从图标之后开始（PRD v1.90，Figma 33I / 33J）。
- 2026-10-28：**全局额度**（PRD v1.89，Figma 33）：侧栏「设置」上方的「额度」（⇧⌘U）打开设置 · 额度，列出每个装了的 agent 的额度、最紧的在前，没有数字时写原因；额度提醒挪到这一页；「刚好用完」的标记从竖线改成条的底层（会话头、浮层、这一页一起改）。还没做：Codex chatgpt 登录下 `planType` 没有实测；通知点击仍打开总览的浮层，没改成打开这一页。
- 2026-10-28：Git · 变更 按 Figma 29R 重排（PRD v1.86）：长 diff 的文件行吸顶可收起、「全部收起」、审阅块和出口区的层级与对齐、方角开关；没有 P0 / P1 的审阅默认勾选最高一级。
- 2026-10-27：右侧栏拖窄时，上方的 context / 额度不再压到视图图标上（窄于 464 收起额度，窄于 408 收起 context，PRD v1.84）。
- 2026-10-27：**合入链路重做**（PRD v1.78，Figma 29）：三个检查点（看 diff、可选审阅、CI）、两个出口（合并到 main 并推送 / 创建 PR）；文字和修代码交给会话里的 agent，提交 / 合并 / 推送 / gh 由 Wavi 执行并把关。见下面“合入链路”。
- 将发布 **v0.21.0**（2026-11-19：所有 agent 加「完全访问」v1.205、实心玻璃下看板状态卡片的玻璃边缘 v1.206、内置浏览器不再自动打开新端口 v1.207、长消息折叠 v1.208、派出的会话跟派活方的权限 v1.209、快捷键悬停才出现和设置 · 快捷键 v1.210 / v1.211、消息从输入框飞上屏 v1.212、终端和 iOS 模拟器挪进「…」v1.213、Claude 标题更早 v1.214、Worktree 多选删除和能删的都能删 v1.216–v1.218）。之前是 **v0.20.0**（2026-11-17：发送即上屏和运行行 v1.199、GUI 对话七处可视化 v1.201、额度重置后跟着降 v1.202、窗口材质「实心玻璃」v1.203、图标换成 Hugeicons 和运行中扫光 v1.204、会话终端右侧留白和左边一致，PRD v1.199–v1.204）。之前是 **v0.19.0**（2026-11-16：英文界面 v1.193、看板 · 进度 + GitHub、leader 会话 F21 v1.198、侧栏多选关闭 v1.197、出口区三个节点 v1.191、PR 评论交给 agent v1.192、背景图片 v1.189 等，PRD v1.177–v1.198）。**v0.18.0**（2026-11-13：F17 右侧栏「终端」和「iOS 模拟器」两个视图、会话头 6 个图标，PRD v1.176）打了 tag，但公证时 Apple 返回 403（开发者协议缺失或过期），没有发布，内容并进 v0.19.0。之前是 **v0.17.0**（2026-11-12：Ultracode F25——开关由用户自己打开、Workflow 运行卡和侧栏 workflow 行；合入链路 v2——Git · 变更 写卡在哪和下一步、已看、⌘K 的 Git 组；GUI 发出的图片留在消息上；窗口材质合成「玻璃 / 实色」；卡片离窗口边留 6；⌘O 启动最近用过的 agent、总览批量操作对每一家生效；热力图去起始线，PRD v1.169–v1.175）。之前是 **v0.16.0**（2026-11-10：定时任务 F24、GUI 派活可视化和 `wavi run` 子会话开成 GUI、GUI 会话的 context 圆环、GUI 对话里连续的工具调用收成一行、新端口自动打开浏览器、设置 · 额度的 token 统计、手机新建会话一律 GUI，PRD v1.161–v1.168）。之前是 **v0.15.1**（2026-11-08：GUI 会话第二轮——对话字号体系和少画线、工具行「图标 · 动词 · 目标」、多文件 diff 和确认卡片 diff、子 agent 原处展开、任务清单、「/」菜单分命令和 Skills、输入框按 Figma 65、发消息前换 agent 和项目、模式和快速、会话标题取 agent 的名字、Pi 走 `pi --mode rpc`；设置外观拆成 外观 / 终端 / 对话、实色时卡片也不透明，PRD v1.145–v1.160）。之前是 **v0.15.0**（2026-11-07：iPhone App 重新设计——连不上时说明原因、工具调用合成一句、头像和表格、只改本会话的模型 · 思考程度 · 权限、Live Activity 汇总行和已过期；窗口材质「实色」；重新加载不丢进行中的事；自动修复交给所有能报告一轮结束的 agent；架构审阅修复，PRD v1.136–v1.144）。之前是 **v0.14.0**（2026-11-05：GUI 会话（F23），Claude / Codex / 15 家 ACP agent 用聊天界面，所有 agent 同一套模型 · 推理强度 · 权限 · 计划，复制和改之前的消息；侧栏按状态分组；卡片贴窗口边；终端和 agent 走系统代理；`wavi` 派活；手机远程 Mac 端，PRD v1.109–v1.135）。之前是 **v0.13.0**（2026-10-31：深色三级字提亮、标题改 Medium、导航行 32 高；菜单和弹出层从触发处长出、缓出曲线更利落、设置弹窗入场、按钮按压、减少动态效果只去位移；官网动效只用 transform、导航不再 hover 乱码，PRD v1.107–v1.108）。之前是 **v0.12.3**（2026-10-30；v0.12.1 / v0.12.2 的 tag 没有构建出来：macOS 14 runner 停机，macos-15 上 stapler 的 UDP 443 连接被断开（actions/runner-images#14924）；发布流水线改用 macos-15 并临时屏蔽 UDP 443，那个 issue 关闭后删掉：主目录会话显示分支；squash 合并后不再给第二次合并、分支移到 squash 提交上（已推送的不动）；读取仓库允许的合并方式；自画背景的 CLI 四周不再有一圈主题色；全屏光场上的文字可读、标题栏 36 px，PRD v1.100–v1.106）。之前是 **v0.12.0**（2026-10-29：macOS 26 上外壳换成系统的 Liquid Glass；侧栏会话行重排、选中是一块流动的玻璃水滴；侧栏「更新」；全屏背景；启动画面；派活确认挂在派活会话的终端下面、Esc 撤回；hook 大载荷裁剪、快照异步、隐藏会话限流，PRD v1.90–v1.99）。之前是 **v0.11.0**（2026-10-28：设置 · 额度 集中显示每个 agent 的套餐额度（⇧⌘U）；Git · 变更 按 Figma 29R 重排，文件行吸顶可收起；应用内菜单去分隔线；光标靠右时输入中文不再让终端横移，PRD v1.85–v1.89）。之前是 **v0.10.0**（2026-10-27：合入链路重做，Git · 变更 一处完成看 diff、审阅、合并到 main 并推送 / 创建 PR，CI 回到原会话并由 agent 修；半透明终端改用 WebGL、中文对齐网格；新 logo，PRD v1.78–v1.84）。之前是 **v0.9.0**（2026-10-26：窗口外壳固定成玻璃，侧栏和右侧栏有开合动效，右侧栏打开时会话工具留在窗口最右，PRD v1.73 / v1.74，Figma 28）。之前是 **v0.8.1**（2026-10-26：主目录作为会话文件夹时不再触发“Wavi 想访问桌面”，PRD v1.72）、 **v0.8.0**（2026-10-25：终端底色可以改、导入 Ghostty / iTerm 主题，PRD v1.71）、**v0.7.0**（2026-10-25：19 家 agent CLI 原生启动、一个面板完成提交 / 推送 / PR 和 AI 写、同任务多解、侧栏显示 agent 图标和分支、设置去分隔线、浮层精简）。之前是 **v0.6.0**（2026-10-22：派活与回报，任何一家 agent 派给任何一家、结果自动回到派活方；PR 闭环到合并：创建 PR 面板、PR 评论回到变更视图、在合并面板合并 GitHub PR、自动修复和通过后合并；审阅结果存盘和另一家来审。之前是 v0.5.0，2026-10-21：多 agent 第二批——这一轮跑过哪些检查、冲突雷达、一题多解 + 总览批量操作、多窗口；文件预览换行和 Markdown；状态准确性、隐藏终端不再重画、守护进程 SIGTERM 修复）。
- 2026-10-27：换新 logo（两条交织的环，米白底；PRD v1.77，Figma Logo 页 `Logo/交织`）：应用图标、官网 favicon、空状态问候图标已换；官网首屏线屏图形（`site/src/assets/orbit.svg`）仍是旧轨道，待定（2026-11-15 随官网改版去掉）。
- 2026-10-25：侧栏会话行多一行「agent 图标 · 分支」，context 和额度浮层只留数字（PRD v1.70，Figma 27）已完成；Claude 的 diff 默认展开、没有只折叠 diff 的设置（只有 `viewMode: focus`，会同时收起所有中途输出）；作者试过后定**不做**设置里的收起开关（Figma 27E 已标取消），用户要的话在自己的终端里用 `--settings '{"viewMode":"focus"}'`。
- 2026-10-24：原生适配更多 agent（第 7 项 ①②，19 家，PRD §6.15）和设置去分隔线完成；一题多解改从对话里发起（方案 A / B 待作者定）。
- 2026-10-24：读完 T3 Code 后定下要借鉴的 7 项（PRD v1.68），见下面“进行中：借鉴 T3 Code”；先做一键提交 / 推送 / PR。
- 下一步（2026-10-21 改）：**外部验证延后到 M5 / M6 之后**（PRD §1.5 v1.55），作者判断产品还不够成熟。多 agent 第二批已全部完成（2026-10-21，v0.5.0）；现在继续做第三批（F21 派活与回报已完成，PRD v1.67）和 M5；分发里剩下的 brew、仓库改名、Discussions 和用户群，以及找人试用，都等那时再开始。
- 2026-10-21：定下 **PR 闭环做到 L3**（PRD F16 v1.63），排在第三批之前，见下面“进行中：多 agent”的“PR 闭环”。
- 2026-10-20：定下多 agent 的方向——一个人消化多个 agent 的产出（PRD §1.2 v1.48），排期见下面“进行中：多 agent”；第一批三项已全部合进 main（2026-10-21：额度恢复和 F16 在 v0.4.0 里，状态准确性、规模基线和守护进程 SIGTERM 修复在 main 上，等下一个版本）。
- 2026-10-20：P0 里能交给 agent 的几项已合进 main（中文输入和链接、WebGL 中文乱码、手动确认项自动化、README 和 issue 表单、官网）。剩下的都要作者动手：Apple Developer 账号、推送 main 并开启 Pages、仓库改名、Discussions 和用户群，以及两份人工清单（清单在作者的「Wavi 待办清单与优先级」文档里）。

## 进行中：原生重写（2026-12-09 定，PRD §6.21 v1.313）

每个单元：单元卡（PRD / Figma / 被移植的 TS 文件 / 验收命令 / 内存预算）→ Claude Code（Opus 5.5 high）在自己的 worktree 实现 → 指挥会话读 diff、亲自跑验收 → Sonnet 审阅 → 合进 main、在这里勾掉。每个阶段结束：全量检查、架构健康检查、内存实测对比。

### L0 · 守护进程泄漏（TS 守护进程，先修）
- [x] soak 脚本复现（`scripts/daemon-soak.ts`：新建 / 输出 / 退出 / attach / detach / hook 投递 / app 不读 socket，每轮 GC 后的 heapUsed + heap snapshot 对比），找到留住对象的根因
- [x] 修复 + 10 s 内的 vitest 回归（N 轮后 heap 有上界），进 `npm run check`
- 结论（2026-12-09）：headless 镜像为每个 OSC 8 超链接留一个 xterm marker，原地重绘的链接永不释放（PRD §6.8 实测 · 内存泄漏）；镜像改为吞掉 OSC 8，回归测试 `src/pty-host/headless-mirror.test.ts`。没客户端时退出、之后没人 attach 的会话原来连 headless 终端一起留着，现在只留最后一屏（`session-host.test.ts`）

### N0 · 地基
- [x] `mac/` 工程骨架：`WaviKit` / `WaviCore` / `WaviDaemon` / `WaviMac` 四个 target（`mac/project.yml` + 本地包 `mac/WaviPackage`），依赖方向由 SwiftPM target 依赖检查；`npm run check:mac`（`mac/check.sh`：分层 import 检查、包的 xcodebuild test、`swift format lint --strict`、xcodegen + WaviMac 的 xcodebuild build）并入 `npm run check`；CI 在 `ci.yml` 的 `mac` job（macos-26）跑，发版流程（macos-15 跑不了 macOS 26 代码）用 `WAVI_SKIP_CHECK_MAC=1` 跳过。包的测试走 xcodebuild：SwiftPM 自己的构建不编译 String Catalog
- [ ] `check:mac` 加死代码检查（periphery，本机未装）
- [x] 对照管线：TS 测试写出纯逻辑的输入 → 输出 JSON（`src/shared/*.vectors.test.ts`，`WAVI_WRITE_VECTORS=1` 写出，否则比对），Swift 测试逐条比对（`mac/WaviPackage/Tests/WaviKitTests/Vectors/`）。第一批：`current-action`（中英文两份，文案在 WaviKit 的 String Catalog，中文为 key）、`program-status`；`session-state-machine` 随 N2 的状态机移植
- [x] `scripts/footprint.sh`：按场景（20 个会话）统计 app 进程树 + 守护进程的 phys_footprint；Electron 版基线写进 PRD §6.21
- [x] 终端引擎实测：GhosttyKit 对 SwiftTerm（UI 和守护进程的 headless 两个角色），结论写进 PRD §6.21：界面 SwiftTerm（CoreGraphics），守护进程 libghostty-vt 1.0
- [x] Figma 设计体系（作者 2026-12-09：先整理设计体系和组件体系，再重构所有界面）：系统层直接引用 Apple 官方 macOS 26 UI kit（组件、Appearance 颜色变量、Sizes、字体样式、材质，作为库使用、不改）；Wavi 层只补 kit 没有的：状态色（别名到 kit 的 Accents）、等宽字样、SF Symbols 7（Figma 里用 SF Pro 的符号字符）、会话行 / 输入框 / 工具行 / diff / 提问栏等组合组件，每个组件写明对应的 SwiftUI / AppKit 视图；作者确认。已画在 Figma 页「macos设计体系」：0 说明、1 基础、2 系统组件、3 Wavi 组件（25 个）、4 深浅对照；作者 2026-12-09 确认组件。第 136 节、137 节（矢量图标库、137A）是手画控件的版本，作废
- [ ] Figma：用这套体系重画全部界面，深浅两套：先 N3 日用版（主窗口 GUI / CLI 会话、侧栏、总览、新建会话、提问栏、⌘K、右侧面板、基础设置），再 N4 各功能；作者确认。N3 已画在 Screens 2 第 138 节（Section `2314:13489`，14 屏 × 深浅：138A GUI 会话 · B CLI 会话 · C / D 提问栏的权限和提问 · E ⌘K · F 新建会话 · G 总览 · H–M 右侧栏的 Git 图谱、文件、浏览器、Worktree、终端、模拟器（git 操作在工具栏的分体按钮，PRD v1.257 / v1.261） · N 设置 · 外观），作者 2026-12-09 确认（「非常好，开干吧」），N3 照此实现；侧栏与窗口背景、总览卡片之间分不清的问题在 138′（Section `2361:19957`，138A2 / 138G2）修正（侧栏浮起：浅底 + 1 px 内描边 + 投影，深色窗口底 #1E1E1E；卡片加底和描边）；N4 的界面画在第 139 节（Section `2364:20714`，2026-12-09，作者授权指挥会话决定、不再逐屏确认）：139A–G 设置（智能体、额度、Worktree、自动化、指令、手机、快捷键）· H / I Git 菜单与冲突态 · J 额度浮层 · K 分屏 · L / N 欢迎页（有 / 没有项目）· M 派活确认条 · O Git 结果句 · P 任务看板，深浅两套，做过 unslop 复查；没画的（看板缩小的两种状态、卡片详情浮层和新建框、欢迎页拖入文件夹）实现时按 Electron 版的行为、用系统组件

### N1 · Swift 守护进程（wire 不变，先在 Electron 版里替换 Node 守护进程）
- [x] 单元 1（2026-12-09）：`WaviDaemon` 说原 wire 协议（`WaviKit` 的 `Protocol.swift` / `Wire.swift`，类型名同 `protocol.ts`）：PTY 会话池（forkpty，termios 和环境同 node-pty / `env.ts`）、新建 / 输入 / 改尺寸 / 结束 / 退出、流控和输出合批、attach / detach / `seq`、没人 attach 时退出的会话留最后一屏；headless 终端是 libghostty-vt 1.0.2（`GhosttyVtTerminal.swift`，换引擎只改这一个文件；`mac/fetch-vendor.sh` 下载并校验，不进仓库），重连快照含备用屏、模式、标题，保留 2000 行（同 TS 的 `MIRROR_SCROLLBACK`，快照放不下时退到 500 / 0 行）。Electron 版设 `WAVI_DAEMON_BIN` 时启动它（`daemon-client.ts`）。对照：`src/main/pty/swift-daemon.test.ts` 用同一段字节脚本比两个守护进程的输出和快照。内存（20 个会话各输出 5000 行、160×48，两边都存 2000 行，`scripts/daemon-soak.ts --load 20 [--bin]`，两次相同）：Swift 89 MB，TS 173 MB、每个会话重新 attach 一次后 198–202 MB；空载 Swift 1.9 MB、TS 17 MB
- [x] 单元 2（2026-12-09）：welcome 报 `hooks`（含 `permissionRelayMs`）和 `pipes: true`，app 不再自己接 hook、自己跑 pipe 会话。hook socket（`HookServer.swift`，curl / Node 发的 HTTP/1.1：token、400 / 403 / 404 / 413、`Expect: 100-continue`、chunked；`hook-token` 持久，`TR_HOOKS_CHECK_MS` 自检后重建）、转发和 `hook-reply`（10 s / PermissionRequest 125 s 答空）、payload 裁剪（同 `hook-payload.ts`）、journal（64 条、64K 以上不带 body、StatusLine / WaviInbox 只留最新、`Wavi*` 调用不记，在 `attached` / `pipe-attached` 里交出）；pipe 会话（`PipeProcess.swift` / `PipeSessions.swift`：登录 + 交互 shell `exec`、行和 `seq`、保留 16M 字符、`answered`、detach 后再 attach、带 stderr 的 `pipe-exit`）；空闲退出（`TR_PTYD_IDLE_MS`，默认 10 s；有待到点的 `wake` 时不退）；`wake`（`open -g -j`）；没连着的会话安静 `TR_PTYD_SNAPSHOT_QUIET_MS` 后写 `terminal-snapshots/<id>.json`，退出、`system-shutdown`、非注销的 SIGTERM 时立即写。对照：`swift-daemon.test.ts` 让两个守护进程跑同样的 hook、pipe、空闲、wake、磁盘快照场景，结果相同。review 后：hook socket 拒绝负数 / 非数字 / 冲突的 Content-Length 和越界的 chunk 大小（400 / 413，守护进程不退出），hook 目录是符号链接或不属本用户时不开 hook，每个连接有 Node 默认的 60 s 头 / 300 s 请求超时（408），同时最多 128 个连接；安静计时触发的快照在主队列外写；`open` 退出后回收
- [x] 单元 3（2026-12-09）：Electron 版能跑在 Swift 守护进程上。`npm run build` 用 `mac/build-daemon.sh` 编 Release 通用二进制（arm64 + x86_64，libghostty-vt 静态链接）到 `out/daemon/WaviDaemon`，electron-builder 放进 `Contents/Resources/daemon/` 并和整个包一起签名（Developer ID、hardened runtime；`scripts/verify-mac-release.sh` 本来就逐个检查 Resources 里的 Mach-O）。开关在 `src/main/pty/daemon-client.ts`：`SWIFT_DAEMON_BY_DEFAULT = false`，`WAVI_SWIFT_DAEMON=1` 单次打开、`=0` 关闭；macOS 26 以前或找不到二进制时仍用 Node 守护进程并写日志；`WAVI_DAEMON_BIN` 照旧用于开发。两种守护进程不互相接管：接管前按 welcome 的 `kind` 判断种类（Swift 守护进程报 `"swift"`，Node 守护进程不带），不是本次要的那种就退役（会话结束，走冷启动恢复），再拉起要的那种。L0 soak 12 轮（`scripts/daemon-soak.ts --bin`）：Node 21 → 23 MB，Swift 2.9 → 5.3 MB，增长来自 hook 请求：已取消的 `asyncAfter` 计时项要到期（请求超时 300 s）才释放。`after()` 改成 `DispatchSourceTimer`（取消即释放）后，40 轮 3.3–3.7 MB、斜率 0.003 MB/轮，2000 个 hook 请求刚结束 `dispatch_source_t` 就回到基线（13 → 13）；buildId 分块读可执行文件，启动时 footprint 12–13 MB → 2.5 MB
- [ ] 现有守护进程 e2e 和 L0 soak 对 Swift 守护进程通过；切换前先问作者。切换前还要查 TCC：打包版、开关打开，在终端里运行一个请求麦克风的程序，看授权框写的是哪个 app（Swift 守护进程是 Resources 里不带 Info.plist 的 Mach-O，Node 守护进程是 app 自己的可执行文件）

### N2 · WaviCore（和 N1 并行）
- [ ] 存储（工作区 / 设置，真实文件往返）· agent 启动参数（§6.6–§6.9、§6.15）· hooks 和状态机 · git / gh / worktree · 派活和 `wavi` CLI · GUI 驱动（stream-json / Codex app-server / ACP）· remote（复用 iOS 的 crypto）· 定时任务 · issue · 用量。`turn-checks`、`agent-team` 移植时，`AgentEvent.checks` / `.team` 从原 JSON 换成类型（调用方的代码要跟着改）。`.tr/settings.toml`（`repo-scripts`，要 TOML 解析）还在 TS，新建会话的「有 setup 脚本」先由 app 传入
- [x] 第 1 单元：存储和 agent 启动参数。WaviKit 移植 `workspace-file`（含 split / window / 派活存档 / 旧版迁移）、`settings`（默认值、清洗、补丁合并）、`agent-launch`（全部 20 个 agent 的 argv、权限档、shell 启动脚本和标记），JSON 读写按 JS 语义逐字节一致（`OrderedJSON`）；WaviCore 在 Electron 的同一个配置目录读写 `workspace.json` / `settings.json`（tmp + rename、300 ms 合并写、坏文件备份成 `.bad-<时间>`）和选配置目录（`Profile`）。对照数据 `workspace-file` / `settings` / `agent-launch` 三份 vectors，真实文件往返用去掉个人信息的样本（`WaviCoreTests/Samples/`）。已知差异（Swift 做不到和 TS 一样）：Swift 的 String 存不了单独的 UTF-16 代理项，截断落在代理对中间时变成 U+FFFD；String 比较按规范等价，只差 Unicode 规范化形式的两个非 ASCII id 在 Swift 里算同一个（ASCII id 不受影响）；JSON 嵌套超过 128 层时 Swift 读不了（逐层递归，512 KB 的线程栈在 debug 构建里约 450 层溢出），JSON.parse 能读（vector「nesting past the Swift limit」）
- [x] 第 2 单元：hooks 和状态机（2026-12-09）。WaviKit 移植 hook payload → 事件 → 会话状态这条纯逻辑：`agent-events`（AgentEvent 和相关类型、`cronLabel`）、`hook-payload`（`trimHookPayload` / `clipText`、`isTodoTool`）、`session-meta` 的 statusLine 部分（`parseClaudeStatusLine`、`autoCompactRuleFromEnv`、`claudeCompactAt`）、`normalize` / `cli-normalize` / `notification`（Claude、Codex、Gemini、Qwen，Pi 和 OpenCode 走 adapter 路径）、`session-state-machine` 和它调用的 `startup-screen`、`tool-call`、`workflow-run` 的 `workflowLine` / `isLiveRun`，复用已移植的 `CurrentAction` / `ProgramStatus`；读环境、时钟、界面语言的地方改成参数（自动压缩规则、`at`、`Lang`）。对照数据五份 vectors：`hook-normalize`（164 个 payload，中英两份）、`hook-payload`、`session-meta`、`agent-events`、`session-state-machine`（36 个场景、281 步，每步中英两份状态）。Gemini、Qwen、Pi 没有实测抓包，payload 按 `cli-normalize.test.ts` 手写；OpenCode 没有 hooks。已知差异：截断（摘要 160、Bash 输出尾 16000、回复尾 48000、定时任务 100 / 500、`clipText` 的头尾、状态行 80）落在 emoji 的代理对中间时，TS 留下单独的代理项，Swift 是 U+FFFD，按这样的输入算的 `toolCallKey` 也和 TS 不同（每处一条 vector，记的是 Swift 的结果）；`Date.parse` 认带时区的 ISO 时间（含 V8 也认的小写 t / z、不带冒号的时差、任意位小数、日期越过月底顺延）和纯日期，不带时区的本地时间和 V8 认的自由格式读成空；`turn-checks` 和 `agent-team` 还没移植，`checks` / `team` 事件先带原 JSON；`workflowLine` 不再要 `now`（阶段耗时没移植，行文不受影响）
- [x] 第 3 单元：git / gh / worktree（2026-12-09）。WaviKit 移植纯逻辑：`git-graph/log`、`git-graph/lanes`、`worktree-files`、`git-merge`、`git-worktrees`、`pull-requests`、`git-failures`、`git-button`（提交 / 推送分体按钮的状态、菜单、交给 agent 的话）、`github-board`，以及 main 侧模块里的规则和文案（`git/run` 的环境和 `pinned` 参数、`git/base` / `remote`、`git-graph`、`git-merge`、`git-worktrees`、`worktree-files`、`pull-requests`、`github-board`）、`archiveBlocker`、`slugify`、`ship` 的类型；WaviCore 跑进程：`ProcessRunner`（posix_spawn，不经 shell，超时、输出上限、取消）和 `GitRunner`，其上是 Git 图谱 / 变更 / diff / 悬停卡、本地合并和 pushBase、worktree 列表和删除、文件树和 git 字母、FSEvents 监听（防抖同 TS）、gh 客户端、PR 状态轮询（actor，回调代替窗口广播，确认框和窗口焦点由 app 传入）、创建 / 关闭 / 合并 PR、提交和推送、GitHub 看板。每条 git / gh 调用的 argv、环境、超时照 TS 逐字节。对照数据：纯逻辑 vectors（中英两份）含 temp repo 里抓的真实 git / gh 输出；`git-scenarios`（7 个场景、405 次 git 调用）和 `gh-scenarios`（13 个场景）让 TS 和 Swift 在同样的 temp repo 里跑同一串调用，经 PATH 上的 git / gh 垫片记下每次的 cwd、argv、环境逐条比对，gh 全是垫片、不连网。IPC 注册、Electron 的 shell / 对话框、工作区路径校验留在 TS（Swift 收已校验的路径）。已知差异：代理对中间的截断是 U+FFFD；Swift 字典把只差 NFC / NFD 的两个 key 当一个、没有 JS 原型上的 key（叫 `constructor` 的分支）；`compareEntries` 用 Foundation 的本地化比较代替 `localeCompare`（57 个名字对照一致）；监听器的事件时机和合并方式与 Node 的 fs.watch 不同；文件名带 tab 时 `parseRawNumstat` 的增删行数是 0 / 0（TS 原样如此，Swift 照做）
- [x] 第 4 单元：复核修正和 git 的剩余部分（2026-12-10）。复核修正：`ProcessRunner` 让每个程序自成进程组，超时和取消先对整组发 SIGTERM、2 秒后还没退出发 SIGKILL，waitpid 收回后不再发任何信号，程序退出后留下的后台任务还占着输出时最多再读 1 秒；收尾命令（合并失败或被取消后的 `rebase --abort`、`reset --keep`，ship 的 abort、临时 worktree 删除和 prune）不受调用方取消影响（`RunOptions.cancellable`），测试在 rebase 停在冲突时取消合并，worktree 不留在 rebase 中（改回可取消时这条测试失败）；PR 轮询先读限流时间再换定时器，中间不再有 await；登录 shell 的 PATH 每个进程只读一次（`LoginPath.once`，gh 默认用它）。移植：`ship.ts`（preflight、合并到 base、再推 base、同步、拉取、拉取 base、撤销提交、继续 / 放弃进行中的操作；分支保护缓存 10 分钟）、`worktree-create.ts`（新建会话的仓库信息和建 worktree）、`archive.ts` / `archive-ref.ts`（归档快照 ref 的记下、恢复、删除），纯逻辑和文案进 WaviKit（`ship-requests`、ship 的结果和文案、`new-session`、`archive`），跑进程的进 WaviCore（`ShipService`、`WorktreeCreateService`、`ArchiveService`）。对照数据：`ship-requests`、`ship-main`、`new-session`、`archive` 四份 vectors（文案中英两份）；`gh-scenarios` 增加 13 个 ship 场景、`git-scenarios` 增加新建会话 / 建 worktree / 归档 3 个场景（57 次调用），TS 和 Swift 记下的每次 git / gh 调用逐条一致。已知差异：`.tr/settings.toml` 不解析，「有 setup 脚本」由调用方传入；TS 只写进控制台的日志（拉取失败、upstream / base 没记下、复制跳过、收尾失败）Swift 不记；`mkdtemp` / `mkdir` 失败的报错是 `strerror` 文字，不是 Node 的格式；英文「1 day ago」用单独的 key（String Catalog 不用复数规则）；「没装 gh」只按「没登录」测（去掉垫片会调到真的 Homebrew gh）

### N3 · 日用版
- [ ] 窗口和 Liquid Glass 外壳 · 侧栏 · 新建会话 · 终端 · 输入框 · 会话头 · 状态 / 通知 / Dock 角标 · 提问栏 · ⌘K · 基础设置
- [x] 单元 1 · 主窗口外壳（Figma 138A / 138G / 138H，深浅两套，2026-12-09）：`mac/WaviMac/` 的 NavigationSplitView（系统浮动玻璃侧栏、红绿灯在侧栏里，新窗口 1440 × 900、侧栏 264 宽）；侧栏按项目分组的会话行（状态图标形状 + 颜色、标题、agent 标志、当前动作、时间），选中是 Session Row 组件的灰色块，↑ / ↓ 切换行，项目的折叠箭头常显，总览、设置，侧栏开关和新建会话是侧栏右上两个小玻璃块；工具栏是会话标签条、额度按钮、git 分体按钮「提交 ⌄」（一块玻璃、中间不画分割线）、四个面板按钮、… 里的终端 / 模拟器；对话列 680 宽居中（右侧栏开时 600），对话和输入框是照 138A 排的静态占位；右侧栏是会话页里自绘的浮动 Liquid Glass 面板（距窗口右、下边 8 pt，320 宽，左边缘拖动 280–560，开关有动画、减弱动态效果时只淡入淡出），首行是 Electron `PaneHeader` 的面板标题行（Figma 138H–M：视图名、项目名，浏览器和模拟器不写项目，Git 有拉取 / 刷新 / 更多，× 关闭，⇧⌘B），Git 的「全部分支」弹出菜单在标题行下面一行；切换视图只用工具栏的面板按钮和 … 菜单，打开的视图的图标是强调蓝（终端、模拟器时是 …）；运行中的图标由 Core Animation 图层转动（渲染服务器驱动，窗口被遮住时停，减弱动态效果时是静止形状；Release 版 6 行在转空闲 CPU 平均 0.7 %，和不转时一样）；总览按状态分四列，工具栏是 进度 / GitHub / 任务 分段控件和过滤框。数据是 `mac/WaviMac/Preview/` 的视图状态结构和 138A 的会话，WaviCore 的模型下个单元接入；界面文案在 app 自己的 `Localizable.xcstrings`（中文为 key，中英两份）；agent 标志由 `src/main/remote/phone-assets.test.ts` 写进 `mac/WaviMac/Assets.xcassets/Agents`（`WAVI_WRITE_PHONE_ASSETS=1`，和手机同一份）。Debug 版的启动参数 `-WaviScreen overview`、`-WaviInspector git`、`-WaviAppearance light|dark` 直接打开对应状态（Release 版一个都不读，`mac/check.sh` 查），`-WaviSnapshot <png>` 把窗口写成图片后退出（截图不需要屏幕录制权限、不点鼠标）。按系统行为保留：代码用 SF Mono、窗口尺寸
- [x] 单元 2 · 终端（Figma 138B，深浅两套，2026-12-09）：CLI 会话的会话列是活终端，界面是 SwiftTerm 1.11.2（`mac/WaviMac/Terminal/TerminalSurface.swift`，只有这个文件认识引擎；SF Mono 13 + PingFang SC，中文占 2 格，回滚 10 000 行，颜色跟随系统深浅），后端是 Swift 守护进程：app 包里带 `WaviDaemon`（`Contents/MacOS`），用自己的目录和 socket（`~/Library/Application Support/<bundle id>/daemon`，不碰安装版和 `npm run dev` 的），没有就 setsid 起一个脱离 app 的进程（同 `spawnOrphan`），所以退出 app 后 shell 还在，重开时 attach 拿快照恢复屏幕。WaviCore 新增守护进程客户端（`DaemonLocation` / `DaemonConnection` / `DaemonLauncher` / `DaemonTerminal`：token、hello / welcome、新建或 attach、输入在进程起来前排队、改尺寸、流控 ack、切到后台降水位、结束），测试对真的 `WaviDaemon` 跑（`DaemonClientTests`）。预览数据里 CLI 会话的行在所在文件夹开用户的登录 shell。流控同 Electron：只 ack 守护进程计过数的实时输出（重连时的屏幕不 ack），进程跑起来之前的 ack 和可见性等它跑起来再发（测试经一个转发 socket 核对 ack 总数、隐藏会话停在隐藏水位）。进程结束的会话离开屏幕后释放它的视图和终端。SwiftTerm 1.11.2 不画输入法的组字文字，由我们的视图画在光标处（上游 1.14.0 起自己画，但 1.12–1.18 要 Metal 工具链）；它常显的旧式滚动条被容器裁掉（138B 没有滚动条，滚轮照常滚）。会话列背景照 Figma：浅色白、深色 #1E1E1E（138A2 起，原为 43 灰）。已知缺口（后续单元做）：守护进程断开后不重连（显示「终端连不上」）；没移植 `retireIfOrphaned` 和退掉其他协议版本的守护进程；不是 UTF-8 的旧式鼠标报告（第 95 列 / 行以外）丢掉，和 Electron 一样（wire 只传文本）。内存（Debug 构建，一个空闲 shell）：app 116 MB，守护进程 4.1 MB + shell 6.0 MB
- [x] 单元 3 · GUI 会话界面（Figma 138A，深浅两套，2026-12-09）：`mac/WaviMac/Chat/` 把 138A 的占位换成真界面，数据是 `ChatStore` 里的视图状态（形状照 `src/shared/gui-chat.ts`，没有移植它），预览内容在 `mac/WaviMac/Preview/ChatPreview.swift`。对话：你的消息是右侧灰泡（最宽占列的 83 %），附件 chip 在泡上方（点开文件，菜单里「在 Finder 中显示」）；agent 文字按 Markdown 的行内格式画（行内代码等宽）；两段文字之间的工具调用收成一行摘要（「读取了 6 个文件，搜索了 3 次」，词和计数规则同 `src/renderer/gui/model.ts`，只有一个调用时是「动词 目标」，点开逐行列出），正在跑的那一轮照 138A 展开：读取 / 编辑 / 运行行（运行中的是转动的状态图标，失败是红三角加「失败」），编辑下面是 diff 块，TodoWrite 是任务卡（「任务 2 / 4」）。输入框：NSTextView（输入法、听写、系统文本服务照常），每个会话一个（`id`，撤销记录和组字不串会话），键同 `model.ts` `composerKey`：⏎ 和 ⌘⏎ 发送、⇧⏎ / ⌥⏎ / ⌘⇧⏎ 换行、⌃⏎ 不做事、输入法组字时不发送、Esc 只在运行中停止；粘贴或拖进文件 / 图片变成附件（图片按扩展名 png / jpg / gif / webp 画 64 pt 缩略图，其他文件是 chip，× 移除），剪贴板同时有文字和图片时文字优先，粘贴的图片数据存进 `<temp>/<bundle id>/attachments/paste-*.png`（不碰安装版的 `<temp>/wavi/`），发送前移除就删文件，启动时清掉一周前的；「+」打开系统文件面板；模型 / 推理强度 / 模式三个菜单（标题 模型 / 推理强度 / 模式，标签同 Electron），context 圆环（「context 已用 N%」），运行中是停止键、否则发送键（空时不可点）；草稿按会话保存在内存里；每个会话是一个 Observable 对象，打字只重画输入框、不重画对话，agent 文字在生成条目时解析一次 Markdown。发送只把消息加进预览对话，不跑 agent；运行中发送在 Electron 是排进队列（ChatPane `willQueue`），这里直接加进对话，排队随 GUI driver 做。深色输入框照 Figma 比系统玻璃暗（叠 50 % 黑），发送 / 停止键的蓝按 Figma 调了 tint。Debug 版 `-WaviKeyCheck <json>` 在 app 内核对 22 条（按键、粘贴、拖放、切会话、打字不重画对话、文字颜色），`-WaviAttach <file>` 给输入框一个附件（截图用）。留到后续单元：接 GUI driver（真的发送、排队、停止）；对话里的文件引用链接（`FileRef`）、Markdown 块级元素（标题、列表、代码块）；context 圆环的弹出详情；斜杠命令菜单；草稿写进工作区文件；Codex / Gemini 等 agent 各自的模型和推理强度列表（预览里都是 Claude 的）；任务卡在 Electron 是输入框上方的托盘，这里照 138A 在对话里；切到会话时输入框不会自动拿焦点
- [ ] 单元 4 · 其余日用界面（Figma 138C–G、138N，深浅两套，2026-12-10；代码和按键检查已完成，截图对照和 unslop 复查未做）：按屏分给 6 个并行执行者，各自在自己的目录里，合并时只在 `MainWindow` / `WaviMacApp` / `Localizable.xcstrings` 汇合。提问栏（`PromptBar/`，138C / 138D）：等你确认 / 回答时卡片顶替输入框（回答后输入框带着草稿回来），权限卡 拒绝 · 总是允许 · 允许（只画 agent 给的选项），提问卡逐题、数字选、↑↓ 移动、「其他…」可输入，键同 `model.ts` `cardKey`（⏎ 允许 / 提交、Esc 拒绝 / 跳过、输入法组字时不提交）；`PromptStore` 按会话排队、和 `ChatSession` 分开（CLI 会话的 hook 也会提问）；被拦下的那条工具行画等待图标（`waitingToolId`）。⌘K（`Palette/`，138E）：会话、新建会话、侧栏开关、设置、总览、右侧栏视图，匹配和排序移植 `match.ts` / `entries.ts`（拼音、子序列、分区排序），↑↓ / Tab / ⌃N ⌃P 移动、⏎ 执行、Esc / ⌘K / 点外面关闭。新建会话（`NewSession/`，138F）：项目、工作目录、基于、智能体（菜单列出全部已装 agent，GUI / CLI 按各 agent 能力置灰）、界面、任务，⌘⏎ 创建、任务框里 ⏎ / ⇧⏎ 换行（同 Electron 的 textarea）、Esc 取消，按项目记住上次的智能体和界面；创建只记下请求，侧栏出现新会话要等可变的 shell 数据。总览（`Overview/`，138G）：列照 Electron 的 `GROUP_ORDER`：等你处理、出错、待审阅、运行中、空闲、已退出（出错一直在，已退出有会话才出现），卡片、过滤（`p:` 项目、`s:` 状态、词）、过滤框里 ↓ 进入看板、↑↓ 选卡、⏎ 进入、Esc 回原会话、`/` 聚焦过滤；关掉的会话从总览和 ⌘K 消失（关掉侧栏行时同 worktree 其余标签仍在 ⌘K）。设置（`Settings/`，138N）：独立窗口 900 × 720，八个分区（外观以外是空页），主题 跟随系统 / 浅色 / 深色 立即生效并存进 `appearance.theme`（Debug 的 `-WaviAppearance` 仍优先），对话字重 细 / 常规 / 中等（PRD v1.267，138N 只画两个），由主窗口以 environment 下发，改动时屏幕上每一行和输入框里已输入的字一起重画；⌘, 打开、Esc / ⌘W 关闭，重开回到上次的分区。会话标签和状态（`Status/`）：每个会话一个 Observable 状态对象，由 WaviKit 的 `SessionStateMachine` 驱动（一行变只重画那一行和标签），Dock 角标是等你处理的会话数，通知规则移植 `controller.ts`（只在已授权时发，从不主动申请权限）；标签 ⌘W 关闭、⌃Tab / ⌃⇧Tab / ⇧⌘[ ] 切换、⌘1–⌘9、悬停出 ×、右键 关闭 / 关闭其他；点系统通知选中那个会话（合并通知打开总览）并把窗口带到前面。Debug 检查（app 内注入按键，结果写 JSON）：`-WaviKeyCheck` 22、`-WaviPromptCheck` 26、`-WaviPaletteCheck` 27、`-WaviNewSessionCheck` 21、`-WaviOverviewCheck` 18（配 `-WaviScreen overview`）、`-WaviSettingsCheck` 16、`-WaviStatusCheck` 42，深浅两套全过；截图参数 `-WaviPrompt permission|question`、`-WaviOverlay palette|newSession|settings`，`-WaviSnapshot` 会拍设置窗口和挂在主窗口上的 sheet。侧栏和总览卡片照 Figma 138A2 / 138G2（Section `2361:19957`）：侧栏在系统浮动玻璃上叠 5 % 填充、1 px 内描边（浅 8 % / 深 12 %）和玻璃图层的阴影（y 2，浅 blur 12 黑 10 % / 深 blur 16 黑 45 %，固定 shadowPath，不另加模糊层）；深色内容区背景 #1E1E1E（原 #2B2B2B，终端和设置窗口同色）；总览卡片 5 % 填充加 1 px 内描边（浅 8 % / 深 10 %），列 272 宽、间距 16、左右边距 16，值集中在 `SidebarPanelStyle` / `BoardTileStyle`。留到后续单元：计划卡、权限卡里的文件 diff、CLI 会话的提问栏；⌘K 的其余条目（新建终端、打开项目、定时任务、Git 各步、历史）；总览的借用终端 / 会话浮层、批量选择、GitHub 和任务两页；设置里外观以外的分区和外观其余各行的读取；真实数据见单元 5。
- [x] 单元 5 · 真实数据（PRD F1–F4、F9、§6.2，2026-12-10）：app 用自己的 profile（`~/Library/Application Support/<bundle id>/`，Debug 版 `-WaviProfile <dir>`），首次启动只读地复制 Electron 的 `workspace.json`（去掉会话）和 `settings.json`，只导入一次（WaviCore `WorkspaceImport`，源文件的字节和修改时间不变）；`Model/WorkspaceStore` 取代预览数据（预览只在 `-WaviPreview`）：侧栏、标签、总览、⌘K 读工作区，新建会话放在项目主 checkout 或已有 worktree（新建 worktree 藏起来，等单元 6），关会话从文件删掉并结束它的进程，重开 app 回到上次显示的会话，终端 attach 回守护进程里的进程。Hooks：CLI 会话启动时带每次启动注入的 hooks（WaviCore `HookLauncher`：Claude 的 `--settings`、Codex 的 `-c`、Gemini / Qwen 的 defaults 文件、Pi 的扩展；终端带 agent shims），守护进程转来的 hook 经 `HookRelay` 变成 AgentEvent 进 `StatusStore`（行状态、通知、Dock 角标，`Terminal/AgentHooks.swift`）；不拦权限（PRD F3）：PermissionRequest / AskUserQuestion 立刻回空 body，会话显示等你处理，答复在 TUI 自己的对话框里，CLI 会话没有提问栏；终端进程的启动 / 重连 / 退出也进状态机，重连时补上 app 关着时守护进程记下的 hook（journal）。同一批处理了 N3 复查的 10 条（主窗口关掉后点通知重开窗口、app 在前台时也弹通知、⌘K 开着时 ⌘W 不关会话、关会话结束终端进程并释放视图、终端连不上时写出原因和错误、⌘K 开着时关掉的会话从列表消失、输入框空闲时的 Esc 交给上层、对话分块缓存、状态对象随会话关闭释放；第 9 条 CLI 行焦点没复现出来，没改）。检查：`-WaviHookCheck`（假 `claude` 走真实路径：hook 命令 → 守护进程 socket → 转发 → HookRelay → 状态；第一轮 6 条：hooks 注入、PermissionRequest 4 ms 内回空 body 且行变等你处理、通知和角标、PostToolUse 回运行中、Stop 变待审阅并通知、终端有输出；第二轮 2 条：重开后行还在、终端带着之前的输出 reattach，关着时发的 UserPromptSubmit 让状态回到运行中），`-WaviModelCheck` 两轮 8 + 3，WaviCoreTests 新增 lifecycle 测试；跑检查前后 Electron 的 `workspace.json` sha 相同。已知缺口：重开后没显示过的会话要等它的终端第一次显示才 attach（期间的 hook 在 journal 里，显示时补上）；没解析 agent 退出标记（OSC 7771），agent 退出、shell 还在时状态不变；状态（最后回复等）不写回 `workspace.json`；不按 agentSessionId 续上对话；todo、turn checks、「总是允许」说明没移植；设置界面没接 `SettingsStore`；项目折叠不保存；GUI 会话仍是预览数据（单元 6）

### N4 · 功能追平
- [ ] PRD F1–F27 逐项（追平清单在 N3 结束时按 PRD §4 和 80 个 e2e 列出）

### N5 · 切换
- [ ] 发版流程（archive、公证、Sparkle）· 追平清单全部通过 · 默认版本换成原生（先问作者）· 删掉 TS 桌面端代码（`site/` 保留）

## 暂停：外部验证（原定 2026-10-19 → 2026-11-16，延后到 M5 / M6 之后，PRD §1.5 v1.55）

目标、指标和需求来源见 PRD §1.5。分发排在新功能前面；这 4 周新开的功能需求都要写明外部来源。

分发（先做）：
- [x] Apple Developer 账号 → Developer ID 签名和公证，下载后不再需要 `xattr -cr`（2026-10-20 流水线接通，v0.3.1-rc.1 试跑、v0.4.0 正式发布；自动更新仍留在 D5）
- [ ] Homebrew：自己的 tap，`brew install --cask` 一行装好。放在公证之后做，因为未公证的 app 经 brew 装上同样会被 Gatekeeper 拦
- [x] 官网 `site/` 部署到 GitHub Pages（2026-10-21 推送 main 后自动部署，https://meloer101.github.io/terminal-reborn/ ；英文版不在这一轮里）；2026-10-21 起 `site/` 是 Astro 项目，Pages 工作流先构建再发布，同一份站点也部署到 Vercel（项目根目录 `site/`，见 `site/vercel.json`）
- [x] 官网域名 https://wavi.autos （2026-11-18，在 Vercel 注册，项目 `wavi`）：`www.wavi.autos` 和 `wavi-pi.vercel.app` 301 到它；页头加 canonical、绝对地址的 hreflang 和 `x-default`、`SoftwareApplication` JSON-LD，`/robots.txt` 和 `/sitemap.xml` 由 `site/src/pages/` 按构建的 `site` 生成；README 链接已换。GitHub Pages 同日停用（作者定）：删掉 `.github/workflows/pages.yml`，仓库设置里关掉 Pages，原地址 `meloer101.github.io/Wavi-Ultraterminal/` 不再有副本
- [x] 官网接入 Vercel Web Analytics（2026-11-20）：`site/` 加 `@vercel/analytics`，`Base.astro` 的 `<head>` 放 `<Analytics />`，中英文两页都计数（访客、页面浏览、来源）；Vercel 项目 `wavi` 的 Analytics 已开启，部署后数据出现在项目的 Analytics 页
- [x] 官网按浏览器语言选中英文（2026-11-21，PRD v1.226）：`site/vercel.json` 两条 307 跳转，`/` 在 cookie `lang=zh`、或没有 cookie 且 `Accept-Language` 以 `zh` 开头时跳到 `/zh/`；页头和页脚的语言链接点击时写 cookie `lang`（`Base.astro` 的脚本，页脚语言链接补了 `hreflang`）。同日官网的仓库链接换成 `meloer101/Wavi-Your_next_ADE`（`site/src/site.ts`）
- [x] 官网「Download for macOS」直接下载最新版（2026-11-18）：链接是 `releases/latest/download/Wavi-<arch>.dmg`，`release.yml` 每次发版多传一份不带版本号的 `Wavi-arm64.dmg` / `Wavi-x64.dmg`（v0.20.0 已手动补传）；默认 Apple 芯片的包，Chrome / Edge 报出 Intel 时换成 x64，Safari / Firefox 报不出芯片，Intel 用户要去 GitHub 页面下 x64
- [x] README 按 v0.3.0 重写，中文在前，加“Wavi 不会做的事”四条（2026-10-20）
- [x] README 改为英文在前（`README.md`），中文另成 `README.zh-CN.md`（2026-10-24，跟随 PRD v1.62 主要市场改为海外）：横幅、徽章、深浅两套真实应用截图（`<picture>`）、官网的比较图和流程图，`docs/assets/readme/`；截图用 `npm run readme:shots` 重拍（演示仓库 + e2e 夹具 + 一个真实 Claude Code 会话，`scripts/readme-shots/`）。同日在 GitHub 上补了 20 个 topic、改了简介、上传了 social preview 图
- [x] 发布视频三部（2026-10-22，HyperFrames 项目；源工程和成片 2026-11-18 移出仓库，由作者在仓库外保管）：A「等你的那一个」主发布片 29 s、B「十个问号」X 预告 22.5 s、C「一个任务，三份答案」功能片 31.5 s；都是 1.5 倍速、英文、同一首 CC BY 配乐（smilingcynic「do robots have a god?」，发布时要署名），关键动作卡在 120 BPM 的拍点上，响度 −15 LUFS。还没做：作者试听确认配乐、中文版（换变量和真实中文界面文案）、发布
- [ ] GitHub 仓库改名为 `wavi`（原在“待作者手动确认”）：链接改动已备好，在分支 `claude/repo-storefront-01d834` 的 `e2acf43`（`package.json` 的 `repository` / `homepage`、README、CHANGELOG、打包和发布配置），作者在 GitHub 改名之后再合并；官网改 `site/index.html` 里那一处。已装 v0.3.0 的用户要靠 GitHub 的改名重定向收到新版本提示，所以 meloer101 下以后不能再建 `terminal-reborn`
- [x] issue 表单：bug 报告和功能建议，功能建议必填“现在怎么绕过去”（2026-10-20，`.github/ISSUE_TEMPLATE/`）
- [ ] Discussions 和用户群：作者开启 Discussions、建好群后，把链接填进 `.github/ISSUE_TEMPLATE/config.yml`，并加到两份 README 顶部的链接行和「Development / 开发」里的 issue 那句旁边

楔子必须先过的一关：
- [ ] 搜狗输入法、豆包输入法和系统拼音下的中文输入（原在“待作者手动确认”）。Orca 的 issue 里输入法吞字、重复上屏、选字被清掉这类问题反复出现，Wavi 在这里不能出错。自动化部分已完成（见下面“这期间修好的”）；还差真机清单 10 步，系统拼音、搜狗、豆包各走一遍

找人、收需求：
- [ ] 在中文开发者社区（V2EX、即刻、Linux.do 等）找同时跑多个 agent 的人，目标 10 个
- [ ] 5 次观察式试用（PRD §1.5），每次的卡点记进下面的“外部需求”
- [x] 竞品 issue 调研（2026-10-20）：三家共约 1.5 万个 issue（Orca 8,490、cmux 4,980、Superset 1,514）。结论：中文开发者有真实需求，但 Orca 已经在做（中文 README、微信群、中文界面），输入法正确只是入场条件；能拉开差距的是原生中文文案、多账号 / 第三方端点、多会话下的渲染稳定性。结果排进下面的“外部需求”
- [ ] 作者自己的三种来源（PRD §1.5）：离开日志、并行数翻倍跑一周、拿 Orca 和 T3 Code 各当主力用 3 天再切回来

这期间修好的（2026-10-20，都来自竞品 issue 或自动化检查）：
- [x] 中文输入和链接：网址和文件路径碰到中文、全角标点就截断（o#30213）；全角标点被打成半角（o#6147）；双空格自动句号；输入法组合中按 Enter / Esc 误触发终端查找、设置里的字体搜索、新建会话面板等（o#17820 一类）。e2e `cjk-input.spec.ts`，单元测试 `links` / `file-links` / `ime` / `keymap`。取舍：路径里直接带中文的网址（如 `/wiki/中文`）会在 `/wiki/` 处截断
- [x] 8 个中文会话下的 WebGL 乱码（s#3572，上游修复 xterm.js#5883 在 7.0.0）：v0.3.0 确实会在字形图集合并后叠字、错字；`atlas-guard.ts` 让图集永远不合并（见 PRD §6.3）。压测 `TR_STRESS=1 npx playwright test e2e/webgl-cjk-stress.spec.ts`，修复前 56 次检查 34 次画错，修复后 0 次
- [x] 和 CC Switch 共存：Claude 被指到第三方端点（settings.json 的 `ANTHROPIC_BASE_URL`、Bedrock / Vertex）或 Codex 用非 `openai` 的 provider 时，会话头不再显示官方账号的额度，token 不计入份额，也不让账号算“在用”（PRD v1.46）。之前同时有官方登录的用户会在 Kimi 会话上看到“Claude 5h 12%”。单元测试 `bridge` / `server`（真实中继脚本）/ `codex-usage` / `transcript-meter`，e2e `session-meta` 新增一条（去掉渲染端的判断它会失败）
- [x] 守护进程收到 SIGTERM 不再结束全部会话（2026-10-21，PRD §6.8 v1.54；来自作者日志里的 3 次和长跑测试）：查证是停掉一棵进程树时连带发来的（Claude 桌面版退出时停掉开着 `npm run dev` 的后台任务，守护进程当时是应用的子进程），不是注销。守护进程改为启动即被 launchd 收养，SIGTERM 只写盘、照常运行；main 报告注销 / 重启 / 关机后才结束会话。单元测试 `sigterm.test.ts`、`daemon-client.test.ts`，e2e `pty-daemon.spec.ts`（父进程是 launchd；SIGTERM 后同一个 shell 还在，重开接回；报告关机后 SIGTERM 结束它们）
- [x] ⌘Q 后重开，守护进程保住的 agent 状态不再卡在“空闲”；弹窗里用真键盘按 ⌘F 不再在弹窗背后打开查找栏。新 e2e：`tui-apps`、`menu-keys`、`quit-keeps-agents`、`notifications`，另加随机事件序列下状态不卡死的性质测试
- [x] 切换会话和右侧栏抽屉结束时终端闪一帧空白（2026-10-27，PRD §6.3）：rAF 里重载 WebGL 或改 canvas 尺寸，重画排到下一帧；addon 还会在 ResizeObserver 里把 canvas 清空。显示改到绘制前，抽屉结束时同步 fit，清空之后立刻补画。e2e `terminal-flicker.spec.ts`，修复前 10 个空白帧，修复后 0
- [x] 半透明终端改用 WebGL（2026-10-27，PRD v1.81 / §6.3）：给 addon-webgl 打补丁（`patches/`、`postinstall`）修掉斜体 / 暗淡格子后的不透明矩形（xterm.js#6116）和底色叠画，半透明终端不再强制 DOM 渲染器、中文回到逐字按网格绘制；DOM 只作回退。e2e `webgl-translucent.spec.ts`
- [x] 半透明终端里中文行超出网格（2026-10-27，PRD §6.3）：DOM 渲染器量字宽时 Chromium 的 `text-spacing-trim` 把连写的全角标点压成半宽，每个单独的 ，；。 多画约 0.8 格，Claude Code 高亮块右边参差、行尾的字被裁半个。改为 `space-all`，行回到按网格裁切。e2e `cjk-dom-width.spec.ts`，修复前一行超出 2.4 格，修复后 0
- [x] 依赖和构建缓存目录的写入不再触发 git 重扫（2026-10-27，PRD F17）：右侧栏开着文件或 Git 视图时，agent 跑 `npm install`、dev server 重建写 `node_modules` / `.next` 等，原来每 250 ms 一次 `git status` + `ls-files`，Git 视图每秒一套约 8 个 git。现在这些目录只刷新已展开的文件夹，状态、文件列表和变更不重读。单元测试 `worktree-files.test.ts`
- [x] 侧栏和终端容器不再随任意会话的 hook 事件整体重渲染（2026-10-27）：`SessionRow` 按画出来的内容比较（`sameRow`），`TerminalPane` 按自己的 props 比较（`rect` 按值）。单元测试 `sidebar/model.test.ts`
- [x] app 换了位置后新建终端报 `posix_spawnp failed`（2026-11-07，PRD §6.8 v1.142）：从 `/Applications/Wavi.app` 启动的守护进程在 app 被拖进废纸篓后还活着，新路径的 Wavi 接管了它，而 node-pty 要执行旧 app 里的 `spawn-helper`。守护进程在 `welcome` 里报告 `spawn-helper` 路径，接管前不存在就淘汰它再拉起新的；旧守护进程看 argv[0]（`src/main/pty/daemon-client.ts` 的 `retireIfOrphaned`）。单元测试 `daemon-client.test.ts`：程序路径不在、报告的 spawn-helper 不在时被换掉，程序还在、中文路径且没有 UTF-8 locale 时照常接管；`session-host.test.ts` 的 `spawnHelperPath`
- [x] e2e 不再留下守护进程（2026-10-27）：守护进程按设计忽略普通 SIGTERM（PRD §6.8），`scale.spec.ts` 和打包测试却用 SIGTERM 清理，机器上积了跑了 6–8 天的守护进程和 agent。改用 SIGKILL（`e2e/daemons.ts`），并在整轮结束时结束本轮各 profile 下还活着的守护进程（`e2e/global-setup.ts`，只碰本轮的 profile）。`pty-daemon.spec.ts` 在负载下丢掉开头几个字（点击时 xterm 还没打开，键盘没进终端），改为等终端拿到焦点、shell 画出提示符再打字：8 路并行 16/16

外部需求（每条写明来源；o = stablyai/orca，c = manaflow-ai/cmux，s = superset-sh/superset，cc = anthropics/claude-code，cx = openai/codex）：
- [x] 设置 · 额度的 token 统计（2026-11-09，PRD v1.167，Figma 69″）：Claude、Codex、OpenCode、Pi、Grok 的本机日志，周 / 月 / 年 / 全部、热力图、按 agent / 模型 / 项目 / 小时。
- [ ] token 统计接其余 agent：Gemini、Qwen、Kimi、Copilot、Amp、Droid、Cline、Auggie、CodeBuddy、Antigravity、Kiro（ccusage / tokscale 有解析，本机没有日志、未核对）；Crush、Goose 只有整场会话的数字；Cursor 本地没有 token。
- [ ] 国产套餐（GLM、MiniMax、Kimi）的额度显示。o#18506、o#21757。现在走第三方端点的会话只是不显示额度（v1.46）
- [x] 状态在 Auto mode、subagent、后台任务下的长时压测，顺带修“两个同时确认的工具调用互相顶替”（2026-10-20，PRD v1.52）。c#1027（44 👍：Running / Needs Input 时对时错）、c#2322（22 👍：通知时快时慢）、o#13600（Codex 自动批准后仍提示需要处理）。先核对了 Claude Code 2.1.304 二进制（`agent_id`、`background_tasks`、拒绝不发 PostToolUse、标题 `✳` = 有对话框，PRD §6.6），再按它写了会话模拟器 `src/shared/agent-sim.ts`，回放进状态机对照真实状态（`src/main/hooks/status-sim.test.ts`）。改动前：Claude 48 小时模拟里显示错误最长 266 s、超过 1 s 的错误占 5.5% 的时间，丢 5% hook 时最长 230 s，Codex 最长 39.5 s——主要是两个对话框互相顶替、子 agent 的调用把“等你处理 / 已完成”改回运行中、批准后工具在跑却还显示等你处理、空闲时 15 s 才检查一次。改后：每个对话框一个待确认项、子 agent 只算它的对话框、`idle_prompt` / 对话框后标题转动 / 屏幕上的对话框参与自愈、需要时立刻改用 1 s 检查（PRD §3.1）；最长 7 s、0.6%，丢 5% hook 时最长 7 s，Codex 最长 4.5 s。Claude 的 PermissionRequest 只在真要问人时触发（Auto mode 放行的不触发），所以 o#13600 那种误报在 Claude 上不会出现；Codex 的“Approve for me”没在真 CLI 上验证。测试：`status-sim.test.ts`（含丢 hook、完全没有 hook）、`session-state-machine.test.ts`（600 段随机序列：等你处理 ⇔ 有待确认项）、`normalize.test.ts`，e2e `asks.spec.ts`（真实 hook 链路），可选的 `TR_STATUS_STRESS=1 … e2e/status-stress.spec.ts`（假 agent 在应用里回放、对照侧栏）。真 CLI 下的并行对话框、后台 agent 请求权限和 agent teams 没跑（花额度，列在“待作者手动确认”）
- [x] 把文件和图片拖进或粘贴进运行中的会话（2026-10-20，PRD F19）：拖到终端上（Finder 或右侧栏「文件」视图）、⌘V 粘贴截图、会话头的回形针（文件和文件夹），都把转义后的路径放进输入行，agent 自己把图片变成附件。c#3435（22 👍）、o#15377。e2e `attachments.spec.ts`；从 Finder 真实拖入还没在真机上走一遍（拖入用的 `pathForFile` 和欢迎页拖文件夹是同一个）
- [x] 套餐额度用完后，恢复时继续（2026-10-20，PRD F11 v1.50）：会话因额度用完停下时，会话头（用完的 UsageChip 之后）和总览行写何时恢复，并给「恢复后发送“继续”」；点了才预约，按钮改写发送时间，再点取消。到点先复查账号额度（还在 100% 就顺延到新的重置时间），再看屏幕：有选择框（Claude 的 `/rate-limit-options`、Codex 的换模型弹窗）或 Claude 自己在倒计时继续时不发，发通知说明；在终端里打字、会话自己继续了就取消。额度用完的错误条不再给“让 agent 修复”。先实测了两家怎么报告限额（PRD §6.6 / §6.7，`scripts/spikes/60-rate-limit-lab.mjs`，本地模拟 429，不花额度）：Claude 是 `rate_limit` 的 StopFailure，Codex 不发任何 hook、之后弹换模型菜单（往里打“继续”回车会换掉模型）；Claude 2.1.304 自己有 `autoContinueAtUsageLimit`。cc#13354（215 👍）、cc#35744（106 👍）、cx#21073（85 👍）、cx#28931（60 👍）。单元测试 `limit-resume.test.ts` / `normalize.test.ts` / `error-next-steps.test.ts`，e2e `limit-resume.spec.ts`。预约不跨 ⌘Q（只在窗口页面里，见已知问题）；Figma 待补（按钮和预约状态，现在照 `/compact` 的样式）；“每次限额自动预约”没做，有人提出再放进设置 · 自动化、默认关。随后其他点击发给 agent 的操作（错误条的“重试这一轮”“让 agent 修复”、审阅、评论和浏览器错误的“发给 …”、插入路径、冲突交给 agent、/compact 按钮）也在这些菜单开着时不打字，提示“终端里有选择框，请先在终端中处理”（`sendRefusal()`，单元测试 `send-protocol.test.ts` / `session-io.test.ts`，e2e 同上；合并面板的 `merge-sheet.spec.ts`，2026-10-27 已删除，没有改名）。拒绝的提示写在被点的地方：合并面板留在原处并在失败行说明，文件视图标题下一行，/compact 下的小浮层
- [ ] Option 当 Meta 的设置项（现在只映射了 ⌥← / ⌥→）。s#1359、c#2120
- [ ] 中文文案通读，统一术语。o#29320、o#8553（Orca 的机翻）
- [ ] 排查中文分支名在旧版 Apple Git 上被截断（Wavi 也用了 `%(refname:short)`，本机没复现）。o#19515
- 先访谈再定：多账号 / 按会话的启动配置（o#11557 17 👍、o#9496、o#9239、c#3317、s#8179；2026-10-20 搁置：换服务商大家用 CC Switch，它改的 `~/.claude/settings.json` Wavi 的会话本来就读；换订阅账号 /logout 再 /login；只剩“两个账号同时跑”，等有用户提出。设计稿留在 Figma 第 19 节，标了搁置）、~~多仓库任务（o#7568、s#2364，各 21 👍）~~（2026-10-24 改为要做，见“借鉴 T3 Code”）、非 GitHub 主机的 PR（o#4703、o#21181、o#15421）、繁体中文界面（o#10592）、国内网络下的安装和更新（三家 tracker 里几乎没人提）

待验证想法（作者自己想到、还没有外部来源，到期再看）：
- 暂无

到期决定（原定 2026-11-16，随外部验证顺延）：
- [ ] 按 PRD §1.5 的三种结果做出决定，结论写在这里

## 进行中：多 agent——一个人消化多个 agent 的产出（2026-10-20 定）

方向见 PRD §1.2（v1.48）。来源是 2026-10-20 的调研：GitHub issue（cc = anthropics/claude-code，cx = openai/codex，加上 o / c / s）、HN / Reddit / Product Hunt、竞品文档，以及 Anthropic、OpenAI 和一线实践者公开的工作流。结论：开会话、看状态正被各家原生产品吸收；审阅、验证、合并和 agent 之间互相踩还没人做好。下面每一条都有外部来源，符合 §1.5 的要求。

第一批（2026-10-21 已全部合进 main）：额度恢复后继续（F11 扩展；cc#13354 215 👍、cc#35744 106、cx#21073 85、cx#28931 60）· 状态准确性和 20 会话基线（见上面“外部需求”和 D1）· F16 PR / CI（见 M5）。

第二批（Wavi 的差异化：审得完、合得进）：
- [x] F20 主区分屏（2026-10-20，Figma 21 Section `301:15658`，PRD v1.49）：从侧栏把会话拖进终端区域（中间替换、边上多一格，已在显示的是挪动 / 互换），拖会话名挪格，细线拖动调大小、双击等分；⌘D / ⇧⌘D 新格先选会话（可过滤），⌥⌘ 方向键换格，⌥⌘W 关格，菜单「显示」里都有；右侧栏、⌘F、回形针、⌘V 跟着键盘所在的格，分屏时 ⌘+ / ⌘- 只调这一格；侧栏标出所有在显示的会话；“看得见”= 任何一格里显示；排法存进 workspace.json，重启恢复，会话关闭 / 归档后其余格补位；总览浮层不变。拆分树在 `src/shared/split-layout.ts`（总览浮层的落点判断也改用它），界面在 `src/renderer/split/`。测试：`split-layout.test.ts`、`workspace-model.test.ts`、`workspace-file.test.ts`、`controller.test.ts`、`split/model.test.ts`，e2e `split.spec.ts`（21A–21H 两种主题截图）、`split-restore.spec.ts`、`menu-keys.spec.ts`。4 格同时输出时的打字延迟见 D1。以后：一格拖出成独立窗口（下面“多窗口第二步”）。cc#30154（264 👍）、o#8377（合并了 o#6197 等）、cc#27725（70）、c#3297（25）
- [x] 冲突雷达和合并顺序（2026-10-21，最小版，PRD F4 v1.57、§6.13）：主进程 `src/main/conflict-radar.ts` 对同一仓库的活跃 worktree 两两、以及各自对基线跑 `merge-tree --write-tree`（和合并预检共用 `mergeTreeConflicts`），未提交改动在临时 index 里快照后也算；只在 ref 变化（防抖 1.5 s）、一轮结束、窗口获得焦点时重算，按两边的提交缓存，最多 2 个 git 进程，git < 2.38 时隐藏。总览列表的“冲突”列、看板浮层标题栏、Worktree 行和详情写“和 xxx 会冲突” / “和 main 会冲突” / “main 已前进 · 落后 N”，悬停列文件；Worktree 详情“让 agent rebase”把 rebase 说明放进输入行、不按回车。纯逻辑 `src/shared/conflict-radar.ts`（排程、合并后谁落后、标记文字）和 `src/renderer/conflict-radar/model.ts`（rebase 说明）。测试：`src/main/conflict-radar.test.ts`（临时仓库：冲突的一对、未提交改动且 index 不变、缓存只重跑受影响的、squash 合并后被合并的退出 / 其余落后或和 main 冲突、20 个 worktree 首次约 1.1 s），`src/shared/conflict-radar.test.ts`、`model.test.ts`，e2e `conflict-radar.spec.ts`（3 个 worktree，截图在 `test-results/conflict-radar/`，两种主题）。**Figma 还没有画面**（总览的冲突列、浮层标题栏、Worktree 行和详情、“让 agent rebase”），现在照 PrTag 和 Worktree 详情的样式。以后：合并面板合并完成后列出受影响的 worktree、建议的合并顺序；没在真实大仓库上测快照耗时。讨论很多（HN 47866750 279 分、r/ClaudeCode 1vtfawm），但几乎没人开 issue（o#18487、cc#74532），先看用的人多不多
- [x] “这一轮跑过哪些检查”（2026-10-21，PRD F9 / F4 v1.56）：从 PostToolUse 的 Bash 调用（命令 + 退出码 / 输出）在本地分出测试 / lint / 类型检查 / 构建，按“上次 UserPromptSubmit 以来”汇总每项检查最后一次的结果；总览“待审阅”行（列表和看板）写 `测试 ✓ · lint ✗ · 类型 未跑`，合并面板多一行（最差的结果 + 每条命令），只提示、不挡合并。`npm run check` 这类脚本按 package.json 展开；管道、`; echo` 之后看不到退出码时读测试工具自己的汇总行，读不出就写“看不出结果”；Codex 没有退出码（§6.7），同样靠汇总行。这一轮只聊天时显示“上一轮”。分类和汇总在 `src/shared/check-commands.ts` / `turn-checks.ts`，main 在 hook bridge 里算（和 todo 同一路径）。测试：`check-commands.test.ts`、`turn-checks.test.ts`、`normalize` / `codex-normalize` / `bridge` / 合并面板 `model` 的单元测试，e2e `turn-checks.spec.ts`（假 claude 跑真实 hook，两种主题截图在 `test-results/turn-checks/`）。**Figma 还没有这一项的设计**：总览行（11 v2）和合并面板（05）需要补一帧，现在按两处现有的元数据和清单行的样式做。回应“agent 说做完了，其实没过”（社区里有人审计过：报告做完 10 个，能用的 7 个）和 OpenAI 的“瓶颈变成人工 QA”。不花 token
- [x] 一题多解 + 广播（2026-10-21，PRD F4 / F9 / F15 v1.60，P2 的 best-of-N 和 F9 批量操作一起做）：新建会话面板「智能体 · 多个」选份数（Claude Code / Codex 各一个计数，一共 2–4 份）、写一段任务，「创建 3 个并发送」在同一基线上依次建 N 个 worktree，每份的 agent 不管显示没有都立即启动，起来后按 §6.9 发送并按回车，每份只发一次；组存进 workspace.json（`attemptGroups`，旧文件照读）。总览顶部“一题多解”一节每组一行，「比较」打开浮层并排各份，标题栏下的对比条写 `+N −M · N 个文件`、这一轮的检查、发送进度、「看 diff」「合并这个」；合并一份后合并面板和组行提供「归档其余 N 份」，确认后才逐个归档。广播：总览 ⌘ / ⇧ 多选，底部条「发送消息…」「停止 N 个」（发 Esc）「关闭 N 个」，确认框引用原文、列出每个收件人，确认后才发。纯逻辑 `src/shared/attempt-groups.ts`、`batch-actions.ts`，界面 `src/renderer/attempts/`、`overview/BatchBar.tsx`；不加新的 IPC（建 worktree、读 diff、确认框都用现有的，main 照常校验）。测试：`attempt-groups.test.ts`、`batch-actions.test.ts`、`workspace-file.test.ts`，e2e `attempts.spec.ts`（假 Claude ×2 + 假 Codex，两种主题截图在 `test-results/attempts/`）。**Figma 还没有画面**：面板的「多个」、总览的组行和对比条、批量条都照 15 / 11 v2 现有样式做，需要补帧。以后：按检查和 diff 大小给各份排序、组在列表里折叠成一行。Orca、Emdash 已有；HN 上“同一句澄清发给几个 agent”的需求
- [x] 多窗口第二步（2026-10-21，PRD F20 · 多窗口 v1.58）：把一格的会话名或侧栏里的会话拖到窗口外松开，在松开处成为新窗口；项目菜单「在新窗口中打开」、「文件 › 在新窗口中打开项目…」⇧⌘O 给项目开自己的窗口（侧栏只列这个项目），「显示 › 把这一格移到新窗口」和会话的右键 / … 菜单「移到新窗口」。每个窗口自己的拆分和键盘所在的格，会话共用、只在一处显示，跳到会话时把它所在的窗口调到前面；关副窗口不结束 agent；所有窗口、位置、全屏存进 workspace.json（可选的 `windows`，旧文件不用迁移），重启恢复。所有窗口由同一个渲染进程绘制（`window.open('about:blank')`），终端换窗口只挪 DOM，回滚和 PTY 流不断，所以 20 会话的规模基线不受影响。纯逻辑 `src/shared/window-layout.ts`，main 在 `src/main/secondary-windows.ts`，渲染端 `src/renderer/app-shell/secondary-windows.tsx`、`SecondaryShell.tsx`。测试：`window-layout.test.ts`、`workspace-file.test.ts`、`split/model.test.ts`，e2e `multi-window.spec.ts`（在新窗口打开项目、拖出一格、关副窗口、菜单移到新窗口，副窗口两种主题截图）、`multi-window-restore.spec.ts`（重启恢复、关掉的不再恢复）。o#6074（38 👍，原话“多窗口是基本盘”；Orca 至今没有）、cc#30154、cc#27725
  - [ ] 副窗口里的右侧栏和总览（这一版只在主窗口，从副窗口打开会把主窗口调到前面）；浏览器视图是挂在主窗口上的原生视图，要先能换窗口
  - [ ] 拖到另一个已经打开的 Wavi 窗口上松开 = 挪进那个窗口（现在一律新开窗口）
  - [ ] Figma 补副窗口、拖出时的提示和空窗口的帧（现在沿用 21 的组件）
  - [ ] 真机走一遍：两块显示器（不同缩放）、副窗口全屏成为单独桌面、合盖 / 拔显示器后恢复位置；e2e 只在一块屏上跑

合入链路（2026-10-27，PRD F16 / F13 v1.78，Figma 第 29 节；取代下面“PR 闭环”里的创建 PR 面板、PR 评论回到 Wavi、回到 GitHub 和 Wavi 自己等合并）
- [x] 调研和方案：用户最在意看 diff 和判断能不能合；8 家竞品里 6 家由应用执行 git / gh；方案文档和 Figma 29（2026-10-27）
- [x] 检查点 1：对比基线写在标题行，风险标记（规则，不花 token）和「这一轮跑过」放在出口上方（2026-10-27）
- [x] 检查点 2：「审阅全部改动」，审阅结果在变更顶部、diff 里只标级别，复审只看新增（2026-10-27）
- [x] 两个出口：合并到 main 并推送 / 创建 PR，主按钮记住仓库上次的选择；agent 写进 `.git/wavi/*.md`，扫一眼后 Wavi 执行（2026-10-27）
- [x] 检查点 3：推 main 后 base 上的 CI 回到原会话；自动修复改为 agent 只提交、Wavi 过刹车再推送（2026-10-27）
- [x] 砍掉：创建 PR 面板、行内 PR 评论和 PR 评论列表、发到 PR、标记已解决、Wavi 自己等检查通过再合并（2026-10-27）
- [x] Git · 变更 去掉分隔线、层级用色块（`bg/section`），自动修复停下时的回答放进底部、PR 行写「main 上也失败」、没跑检查不打勾（2026-10-27，PRD v1.79，Figma 29J / 29K2）
- [x] Git · 变更 按 Figma 29R 重排：展开的文件和 diff 内缩成块、文件行吸顶点一下收起、「全部收起」；审阅块操作进标题行、总评 1 行、发现两行和「其余 N 条」；出口区 28 行高（结论 → 事实 → 开关 → 决定底面）、PR #N 进结论行、方角开关（设置同步）；没有 P0 / P1 时默认勾最高一级（2026-10-28，PRD v1.86）
- [x] 已合并的 worktree 不再给「合并到 main…」，合并面板没东西可合时只写一行结果和「关闭」（不跑审阅、不列检查）；Worktree 详情的操作改成灰色底块、和标签列对齐（2026-10-27，PRD v1.83，Figma 第 30 节 `537:23660`）。测试：`src/main/git-merge.test.ts`（快进合并后 `merged: true`）、`src/renderer/panels/merge/model.test.ts`
- [ ] 作者在真实仓库各走一遍出口 A / B 和一次自动修复
- [ ] Figma 后再做：审阅自动时机收成一项「出口前自动审」、换对比基线

合入链路 v2（2026-11-10，2026-11-11 三轮审阅修复；PRD v1.170 / §6.19，Figma 73 `1150:53245`；来源见 PRD v1.170 变更记录：用户 issue、HN / Reddit 和 Orca、T3 Code、Paseo 的源码；Wavi 自己的仓库没有 issue，没有一手反馈）
- [x] 链路状态是一个纯函数：`src/shared/ship-chain.ts` 的 `shipChain`（规则 a–g，状态行、主按钮、另一步、⋯ 的全部操作和原因；勾选数和变更列表的 HEAD 也是输入），`exit-model.ts` 改成它的适配层，手机协议不变；创建 PR 在 agent 写之前就按 gh / 远程挡住
- [x] 失败说人话：`src/shared/git-failures.ts` 按步骤把 git / gh 输出分成十几类，每类一句话和唯一的下一步（拉取 / 交给 agent / 改为创建 PR / 提交… / 重试 / 没有）；所有出口、PR 和查询结果都带上
- [x] 主进程：预检补齐链路要的字段（gh、远程在不在 GitHub、停着的操作和没解决的文件、落后基线、merge-tree 冲突、是否推送过、和远程分支的领先 / 落后、基线推到哪个远程、拉取拉哪个）；`ship:sync`（只 fetch 基线和分支自己的 ref → 快进基线 → merge-tree 预检 → 没推送过的 rebase、推送过的 merge，从不推送）、`ship:pull`（只 fetch 分支推到的 ref，只快进）、`ship:operation`（继续 / 中止，中止会丢东西时先确认）；推送没推送过的分支 `push -u`；只有 github.com 和 gh 登录过的主机算 GitHub；PR 查询失败保留上次的 PR 并记 `PrStatus.error`；已合并的 PR 只在本地还在它的 head 上时算合并；原来吞掉的错误返回或写日志
- [x] 两轮审阅修复（2026-11-11，commit 8a59b3e 和之后的改动；第一轮 50 条修了 49 条，第二轮 27 条修了 26 条、1 条部分修复）：有 upstream 配置就算推送过；基线推到基线自己的远程（`baseRemoteFor`），本地合并面板写「合并后推送到 <远程>」，基线跟踪别名分支时不推；Wavi 的 merge / rebase / fetch / push 固定参数，git 和 gh 一律英文输出（PRD §6.19）；中止 前确认；已提交行的 stamp 带 blob（symlink、子模块这类 mode 不是 100644 的行升级后 stamp 变一次，它们的「已看」重置一次）；「合并 PR #N…」等 PR 的详情；运行中勾选框锁住，写说明的 agent 被告知勾选了哪些文件；运行记住开始时的 tip 和它的提交；交给 agent 的文字以「（来自 Wavi）」开头、≤ 800 字、命令里的 ref 按 shell 引用；推送保护和签名规则单独成类；手机的出口按 Mac 的勾选
- [x] 第三轮审阅修复（2026-11-11，PRD v1.170 变更记录 ⑪）：拉取 时远程分支已被删写「<远程> 上已经没有分支 <分支>」、HEAD 不动；gh 正常退出却读不出 PR 详情时记 `PrStatus.error`「没能读到 PR #N 的详情」；同步 的第二步和冲突交给 agent 的命令写主进程实际用的 ref（`onto` / `ontoRef`：`rebase 到 origin/main`、`git rebase refs/remotes/origin/main`），远程分叉的说明拉 `refs/heads/<分支>`；基线没跟上时「拉取 <base>」一步画成 ⓘ、原因单独一行（73K1）；「远程有本地没有的提交 · N 个」（按远程跟踪 ref 数得出、PR 查询没另报时）；状态行写着和基线冲突时 PR 行不再写「和基线冲突」；预检还在跑时按钮和菜单写基线分支名，开着的 ⋯ 菜单跟着链路原地更新；锁住时没勾的框照常（73K3）；hook 输出和扫一眼的输入框有内描边（73K2）；git / gh 失败按主进程留下的全部输出分类（stdout 加 stderr 的末尾 8 KiB；只显示末尾 40 行），出口 A 的 rebase 失败按 git 的完整输出分类（签名等用那一类的话）；出口 A 的运行重载后主进程拒绝提交时认出自己已做的提交、接着合并，超过 2 MB 被截断的 diff 不当证据（`diffSinceWithCut`）；后台写 PR 文字按 `baseRemoteFor` 对比基线；PR 未解决评论、审阅块的发现、浏览器控制台错误、错误条的「让 agent 修复」也以「（来自 Wavi）」开头；同任务多解汇报里的命令按基于的 ref 写（远程分支是 `refs/remotes/…`）
- [x] Git · 变更：状态行代替置灰按钮的悬停、⋯ 菜单、提交…（勾选文件，没人写时自己写说明）、同步 / 拉取 / 推送 / 继续 / 中止、失败步骤下的一句话和一个按钮、出口 A 用仓库的合并方式、全部合并后「归档…」（不自动）、`#N ? 查询失败`（侧栏、总览、PR 行）、⇧⌘M 只执行出口和「合并 PR #N…」
- [x] 已看：每个文件行的 ○ / ✓ / ◉ 标记、`已看 N / M`、「未看」筛选，按 worktree 存在 workspace.json 的 `reviewMarks`（PRD F5）
- [x] ⌘K 的 Git 组：当前 worktree 现在能执行的链路操作，加「审阅全部改动」「打开 PR #N」
- [x] F13 内置审阅带上用户在这个会话里提的要求（最多 20 条 / 6,000 字，引用为数据，缓存键不变；Wavi 自己的文字不算）
- [x] 测试：`src/shared/{ship-chain,git-failures,review-progress,background-review,workspace-file,saved-runs,ship-handoff}.test.ts`、`src/main/{ship,pull-requests,background-review,git-merge,git-graph}.test.ts`、`src/main/git/run.test.ts`、`src/renderer/pull-requests/{chain-zone,exit-model,ship-flow,ship-runner}.test.ts`、`src/renderer/remote/exits.test.ts`、`src/renderer/panels/git/changes-model.test.ts`、`src/renderer/review/asked.test.ts`；第三轮加了 `src/main/pr-writer.test.ts`、`src/shared/attempt-groups.test.ts`、`src/renderer/ui/menu.test.ts` 的用例；e2e `ship-chain.spec.ts`（(a)–(l)，两种主题截图在 `test-results/ship-chain/`）、`review-progress.spec.ts`，`merge-chain.spec.ts` / `conflict-radar.spec.ts` / `git-panel.spec.ts` 跟着改了文字。用例清单见 PRD F16「合入链路 v2 · 验收」
- [ ] 作者看 Figma 73（35 帧：73A–73J 还没看过，代码先照它做了；73K1–73K9 是 2026-11-11 照代码补画的）；和代码不一致处见下面「待作者决定」
- [ ] 待作者决定：
  - 每段放进输入行的 Wavi 文字都以「（来自 Wavi）」开头：这是看得见的文字变化，也改了这一块之前就有的交给 agent 的文字（冲突雷达的「让 agent rebase」、CI 修复、PR 未解决评论、错误条的「让 agent 修复」）；同任务多解的汇报不加它（抬头仍是 `[Wavi 同任务多解汇报]`），这一轮只改了它命令里的基线 ref
  - Figma 73K1–73K9 待看（73K5 画的 PR 冲突时的自动化开关和代码不一致，第二轮记下，第三轮没再核对）
  - 73 和应用不一样、来自设计本身、没改的：底部按钮行 36 高，按钮离 28 的节奏差 2px；主按钮伸出内容列 6px；MenuItem 在 Figma 里 30 高、应用里 28；73C3 在「同步 main」上画了 ⇧⌘M，代码只在快捷键真能执行的主按钮上显示；被挡住的主按钮应用里画成实心置灰、73K4 是 ghost；info 和 blocked 用同一个图形
  - 截图上看到、早于这一块、没动的：Ship 块的步骤 18 高、节奏是 22；灰色的「提交说明」标签；合并面板的两行灰色说明、32 的节奏、Esc 关不掉完成后的面板、深色主题里面板上一条浅色竖线；0 个提交时留着空的「已提交」组标题；开关的滑块两种主题画法不同
- [ ] 浅色版只有 73 的一部分帧（73K 里只有 K8 / K9）
- [ ] 每个出口在一个真实 GitHub 仓库上各跑一次（合并到 main 并推送、创建 PR、推送到 PR、合并 PR，加同步、拉取、被拒的推送、分支保护和规则集）：PR 的创建、合并、保护规则和 GitHub Enterprise 主机判断都只对假 gh 跑过（PRD §6.19）；和上面「作者在真实仓库各走一遍出口 A / B」一起做
- [ ] 内置审阅带上用户要求这件事没用真实的 agent 跑过
- [ ] 出口 A 已把合并留在本地基线、推送因远程基线有本地没有的提交被拒时，Ship 块只剩「取消」（被拒的 ref 是基线时 `non-fast-forward` 没有下一步，「重试」和「改为创建 PR」都不给），要到终端里处理
- [ ] 没存开始 tip 的旧存档（存档记下开始 tip 之前存的运行）重载后部分勾选时会再提交一次、被「勾选的文件已经没有改动了」拒绝
- [ ] 同步按 `origin/<base>` 做完后，完成提示仍写「已同步 <base>」
- [ ] 拉取：分支有 upstream 却没有远程跟踪 ref 时（single-branch / 浅克隆），预检数不出和远程分支的领先 / 落后，拉取 只取到 `FETCH_HEAD`，链路不知道远程有没有新提交、拉取 一直可点
- [ ] 基线跟踪远程上另一个名字的分支（main → origin/master）时只是不推送；对比 ref（只看 `origin/<base>`）、分支保护（按基线名查）、「重试」比对的远程 ref 和基线 CI 仍按 `<远程>/<base>` 读，读到的不准
- [ ] 分支发布在 fork 上时，创建 PR 检查「分支没有比 <base> 新的提交」读的是 `remoteFor` 那个远程上的 `<base>`（`src/main/pull-requests.ts` `createPullRequest`），fork 的基线落后时领先数多算
- [ ] 本地合并面板选 rebase 方式时，rebase 的任何失败（含签名）都报成「合并时遇到冲突，已恢复原样：…」（`git-merge.ts` 回 `reason: 'conflict'`）；出口 A 已按完整输出分类
- [ ] Ship 块开着时 PR 行仍显示 gh 的提示行「创建 PR 需要 GitHub CLI…」（`ghHint` 在状态行隐藏时为真）；Ship 块里完成的步骤用主文字色，73K1 是次级色（所有完成的步骤共用）
- [ ] 没有 `AUTO_MERGE`（git < 2.42）时中止的确认把 git 自己 staged 的文件也列进去，文案仍写「已解决或改过」；这条路径只在删掉 `AUTO_MERGE` 的仓库里测过。git < 2.38（没有 `merge-tree --write-tree`）时同步的退路没有测试；旧版 gh 的 `--json headRefOid` 未确认（PRD §6.19）
- [ ] 停着 merge / rebase / cherry-pick 又有行内评论时，底部左边只有「发给 / 放弃」，没有「中止」，⋯ 和 ⌘K 里也没有（PRD F5）
- [ ] 新 worktree 建分支前的 fetch 失败和 `branch.<name>.base` 没写进去只写主进程日志，界面不显示
- [ ] `src/main/git-graph.ts`（图谱的「拉取」）和 `src/main/worktree-create.ts` 的 `git fetch --all --prune` 没有用 `pinned` 固定参数
- [ ] 「交给 <agent>」端到端只用假 hook 的 Claude 跑过；Codex、其余 CLI agent 和 GUI 会话只读过代码（插入输入行走的是 §6.9 的通用链路）
- [ ] 手机照旧只有两个出口和归档（按 Mac 的勾选提交），没有新的手机界面：没有提交… / 同步 / 拉取 / 继续 · 中止 / 已看（PRD F22）
- [ ] 「已看」没有键盘快捷键
- [ ] 失败分类读不到 stderr 末尾 8 KiB 之前的部分（`src/main/git/run.ts` 的 `MAX_STDERR`）：推送保护列出很多密钥、输出超过 8 KiB 时开头的 `GITHUB PUSH PROTECTION` 被截掉，剩下的 `repository rule violations` 会被认成「<base> 受保护」并给「改为创建 PR」（读代码推断，没有复现）
- [ ] 拉取 时远程分支已被删：主进程挡住并写原因，Ship 块仍把这一步画成没通过并给「重试」，重试得到同一句话
- [ ] 其余技术尾巴：`src/shared/pull-requests.ts` 的 `prReviewSummary` 仍写「和基线冲突」（只有测试调用它）
- 不做（这一轮）：在 Wavi 里 Approve / Request changes（目标用户审的是自己 agent 开的 PR，GitHub 不允许批准自己的 PR）；按 hunk 暂存（PRD §1.4：diff 只做审阅，不做编辑）；非 GitHub 主机（仍在「先访谈再定」，还没有访谈结论）；stacked PR（「借鉴 T3 Code」第 1 项的三期）；多仓库（「借鉴 T3 Code」第 6 项，要单独设计）；冲突编辑器（冲突交给 agent）；选基线分支（换对比基线排在上面「Figma 后再做」）；按一轮看 diff（这一轮的范围外，还没排进任何一批）

PR 闭环（2026-10-21 定，PRD F16 / F13 v1.63；排在第三批之前；外部来源：Conductor、Orca、Superset 在应用里看 PR 评论、发回 agent、合并 PR，Claude Code 桌面版的 Auto-fix 和 Merge when ready，Cursor Bugbot 自动修复限 3 次，o#9512 15 👍，GitHub community#189767）：
- [x] Figma：创建 PR 面板、变更视图的 PR 评论、合并面板的“合并到 GitHub PR”、PR 那一行的两个自动化开关（2026-10-21，Section 22 `364:13861`，待作者确认）：22A 创建 PR、22B / 22B2 变更视图（GitHub thread 落在 diff 行上、审阅行“发到 PR”、自动修复 / 通过后合并开关、PR 评论）、22C 合并到 GitHub PR、22D 检查还在跑、22E 自动化状态；新组件 PrThread、PrNote
- [x] F13 审阅结果按 worktree 存盘（每个留最近 10 次），复审不再报已忽略的发现（2026-10-21）：主进程 `review-results.json`（`ReviewResultsFile`），重启后同一份 diff 直接给存下的结果（`cached`），变更视图和合并面板打开时读回；删掉或取消勾选一条审阅评论算忽略（再勾上恢复），复审按“文件 + 标题”滤掉并写“另有 N 条你之前忽略过”。测试：`src/main/background-review.test.ts`（重启后不重审、忽略的不再落、再勾上回来）、`src/shared/background-review.test.ts`、`src/renderer/review/background.test.ts`
- [x] F13 另一家来审（Claude 写的由 Codex 审，反之亦然），设置 · 自动化 · 代码审阅（2026-10-21）：「谁来审」分段、Claude / Codex 两个审阅模型（旧的单个模型名是 OpenAI 的就挪到 Codex）；另一家没装时改用会话自己的并写明；状态行写“Codex 审阅找到 N 条”。测试：`background-review.test.ts`（假 codex 审 Claude 会话、`pickReviewer`）、`settings.test.ts`，e2e `settings.spec.ts`
- [x] L2 创建 PR 面板：标题、正文（PR 模板 / 提交说明）+ 证据块、草稿；“推送前审阅”打开时创建 PR 也先审。界面已接上（2026-10-21）：`src/renderer/pull-requests/CreatePrSheet.tsx`（2026-10-27 随面板删除，PRD v1.78），正文用 PR 模板（`.github/pull_request_template.md` 等，不分大小写）或提交说明，证据块由 `evidenceBlock` / `withEvidence` 生成，从正文里删掉就不再加；面板说过会推送，第一次推送不再弹原生确认。e2e `pull-requests.spec.ts`（截图 `create-pr-sheet`）
- [x] L2 PR 评论回到 Wavi：一次 `gh api graphql` 取 checks、审批、合并状态和没解决的 thread；行内落成 F5 评论、PR 级评论列在 PR 行下；勾选“发给 agent”（不按回车）。主进程已接上（2026-10-21）：打开 / 草稿 PR 每次查询多一次 GraphQL（`PR_DETAILS_QUERY`），结果在 `PullRequestInfo.details`（thread、PR 评论和 review 正文、审批、`mergeStateStatus`、必需检查、仓库允许的合并方式、gh 用户），失败时沿用上次的；界面待做。界面已接上（2026-10-21）：thread 是变更列表里的一种定高行（`changes-model.ts` 的 `thread`），只放在“已提交”组、GitHub 还能定位的行上，默认勾选；其余和 PR 级评论在“PR 评论 · N”；文件有没提交的改动时标“可能已改”。“发给 … · N”一起发，发过的 thread 取消勾选。e2e 截图 `changes-pr`
- [x] L2 回到 GitHub：标记已解决（可附回复）、把 Wavi 审阅发到 PR（只发 COMMENT）。主进程已接上（2026-10-21）：`pr.resolveThreads`（只认 PR 上还没解决的 id，多条先确认）、`pr.postReview`（确认写明 @账号；行不在 PR 的改动里时改成一条总评论；这两个 2026-10-27 随「回到 GitHub」一起删除，PRD v1.78，代码里已搜不到），GraphQL 变量走 stdin；界面待做。界面已接上（2026-10-21）：thread 行上“标记已解决”、审阅行上“发到 PR”（只发勾选的发现）
- [x] L2 合并 GitHub PR：合并面板“合并到”分段，预检（必需检查、本地和 PR 是否同一份、`--match-head-commit`）、仓库允许的方式、删除远程分支、检查通过后合并（GitHub auto-merge / Wavi 等待 / 合并队列）、合并后拉基线和归档。主进程已接上（2026-10-21）：`pr.merge` / `pr.cancelMerge`，本地有没推送的提交时先推送再等检查；合并后删远程分支（不碰本地）、拉取基线并在干净时快进。测试：`src/main/pull-requests.test.ts`（假 gh 认 `api graphql` 和 `pr merge`，真推送到本地 bare 仓库）、`src/shared/pull-requests.test.ts`。合并队列只按 gh 帮助实现，没在真实仓库上试过；界面（合并面板的“合并到”分段）待做。界面已接上（2026-10-21）：有打开的 PR 时合并面板默认“GitHub PR #N”，可切回“本地”（`PrMergeSheet.tsx`、`pr-model.ts`）；本地有没推送的提交或检查还在跑时按钮是“检查通过后合并”；合并后可归档。e2e 截图 `merge-pr`
- [x] L3 自动修复：按 PR 打开，必需检查失败或允许名单里的新评论 → agent 空闲时发出；每个 PR 最多 3 次、同一失败只发一次、agent 没推送就停，停下时提醒（2026-10-21）：`src/renderer/pull-requests/auto-fix.ts` + `auto-fix-model.ts`；发出的消息以“（Wavi 自动修复 第 N 次）”开头，用户自己发消息就清零；开关只存在窗口里，重启后按 设置 · 自动化 · PR 的默认值
- [x] L3 通过后合并：检查通过、没有没解决的允许名单评论、审阅没有 P0 / P1、不是草稿 → 合并（2026-10-21）：开关 = GitHub auto-merge（仓库没开时 Wavi 等），检查失败时也可以打开（等修好）；出现允许名单里的评论或审阅有 P0 / P1 时自动关掉。设置 · 自动化 · PR：证据块开关、两个开关对新 PR 的默认值、次数上限 1–5、机器人允许名单
- [x] 真实 GitHub 仓库上走一遍：创建 → 机器人评论 → 发给 agent → 修复推送 → 标记已解决 → auto-merge / 合并队列（同时补 M5 里“还没在真实仓库上走一遍”）（2026-10-21，公开测试仓库 meloer101/wavi-pr-loop-test 的 PR #1 / #2，结论见 PRD §6.11）：除合并队列外全部走通（免费账号的仓库开不了合并队列，没测）；评论用作者自己的账号代替机器人发；自动修复没在真实仓库上跑（要真的 agent）。走的时候修了三处：CI 日志里字面的 `^[[…m` 和 BOM、过时的 thread 在“PR 评论”里也能标记已解决、GitHub 自己合并后拉取基线。第三次（PR #3）用模拟的 agent（假 Claude 给出审阅结果；收到自动修复的消息后由测试脚本提交并推送）走了“创建 PR 时自动审阅 → 证据块进 PR 正文 → CI 失败自动修复（自己按回车）→ 通过后合并 → 基线跟上”，并修了三处：upstream 指向 origin/main 的分支会被直接推到 main（v0.4 起就有）、合并后变更视图底部仍显示“创建 PR / 合并到 main”、自动修复在 PR 列表和详情两次查询结果不一致时发出了没有日志的消息（现在重新查询，并等日志出来，最多 3 分钟）

第三批（先实测或先访谈）：
- [x] F21 派活与回报（2026-10-22，PRD F21 / §6.14 v1.66–v1.67，跨厂商 L4：任何一家 agent 都能派给任何一家，结果自动回到派活方；合并、推送、归档、批准权限仍只由人做）。外部来源：Orca orchestration（stablyai/orca#12988 空闲时往派活方终端里打提示，#21745 / #22651 因此替用户答了问题、混进草稿）、T3 Code `delegate_task`（pingdotgg/t3code#4499 做完叫醒父会话）、Nimbalyst meta-agent、Superset / cmux / Conductor / Vibe Kanban 只到派活方自己轮询；stablyai/orca#13079、#4376。实现前读了上面几家的源码（工具描述、子会话简报、合批和 ack、防环、深度限制）
  - [x] 实测（Claude 用 Haiku 两轮、Codex 用假模型）：Claude 收件箱的行格式、空闲时开新一轮、MCP server 拿得到收件箱和 `TR_*`；`codex queue` 送进 Wavi PTY 里的 Codex TUI（空闲、忙时都行），两个 Codex 的 hook 环境不串；Codex 的 MCP server 要 `env_vars` 才拿到 `TR_*`；`claude/codex -- "<文字>"` 起交互界面并提交首条消息。结论在 PRD §6.14
  - [x] 每次启动注入 stdio MCP server（`src/main/dispatch/`，Claude `--mcp-config`、Codex `-c mcp_servers.wavi.*`），经 hook socket 转给窗口（`broker.ts`，7 秒内答不了就让 server 轮询），守护进程不记这类请求；5 个工具、确认面板（`DispatchSheet`）、上限 4 个、判重、子会话没有工具；设置 · 自动化 · 派活两项开关；agent 启动参数全部改由 main 拼（`hostLaunch`），首条消息和模型放在命令行上
  - [x] 回报：一轮结束 / 出错 / 退出 → 报告（分支、diff 统计、检查、冲突、最后一条消息摘录），3 秒合批、每个子会话只留最新一份、`read_result` 读过的不再送、每小时最多 20 次；Claude 走收件箱、Codex 走 `codex queue`，送不进去时留在派活会话下方的「送进去」条（`HeldReportsStrip`）
  - [x] 界面：侧栏子会话紧跟派活会话、缩进一级；会话头“由「…」派出”；~~总览“派出的会话”一节和「比较」~~（2026-12-05 删除，PRD v1.277：不需要）；workspace.json 存 `dispatchedBy` / `dispatchTask`
  - [x] 测试：e2e `dispatch.spec.ts`（6 个，真实链路，两种主题截图在 `test-results/dispatch/`）；`src/shared/dispatch.test.ts`、`src/main/dispatch/*.test.ts`、侧栏和存盘的单元测试
  - [x] 真实 Claude / Codex 互相派一次活（2026-10-22，作者同意后跑，PRD §6.14）：Claude（Haiku）派给 Codex、Codex 派给 Claude 都走通，Claude 派完会按工具说明结束这一轮，报告到了会读、会自己调 `read_result`。作者的 Codex 服务商当天对 `gpt-6-sol` 返回 503，所以 Codex 用的是真 CLI + 本地假模型；真 Codex 模型自己会不会照说明派活还没看到。顺带修了两处：Codex 默认对每次 MCP 工具调用都先问用户（现在注入 `default_tools_approval_mode="approve"`），以及一轮结束却没有回复时报告写明“可能出错了”
  - [x] Figma 补 F21 的画面（2026-10-29，Figma 第 40 节；总览一节和待送报告条照旧，没有另画）
  - [x] 确认挂在派活会话下（2026-10-29，PRD v1.99，Figma 40B–40F）：派活会话变“等你处理”、写 `想开 N 个会话`；终端下方的确认条代替全窗面板；侧栏状态图形列画细线连到每个子会话
  - [x] Esc 打断等待中的 `start_sessions` 时收掉确认条（2026-10-29，PRD F21 v1.99 / §6.14 实测：Claude 发 MCP `notifications/cancelled`，Wavi 的 server 转成 `WaviCancel`）；agent 退出时自动当作拒绝。Codex 按 Esc 时发什么没实测。修（2026-10-29）：开着「自动开始」时，Wavi 还在准备这批会话就按 Esc，会话照样开出来；取消过的 callId 也一直留在内存里（`handler.test.ts`）
- [ ] F21 重做（PRD v1.103，2026-10-30 定）：`wavi` 命令代替按厂商注入的 MCP server，任何能跑 shell 的 agent 都能派活；19 家都能派和被派，回报分三档（原生通道 / 复用 §6.9 发消息链路加两道检查 / 「送进去」条）；最多两层、只确认第一层；子会话 `wavi report` 主动报 + Wavi 兜底；`--base snapshot` 给审阅用；报告送进去时子会话一轮结束不提醒用户；侧栏写 agent 和模型
  - [x] 实测 5 项（2026-10-30，PRD v1.104 / §6.14）：Claude 能跑 `wavi`；Codex 能跑但默认沙箱拦 unix socket → `wavi` 改用文件通信，Codex 配置一项不动；Pi 扩展 `sendUserMessage` 送进 TUI、草稿保留；Claude / Codex / Pi / Grok 能按次追加系统提示；快照带未提交和未跟踪文件；PATH 改写进 `-c` 脚本
  - [ ] 实测 OpenCode `prompt_async`（本机没装 OpenCode，未测）
  - [x] Figma 第 44 节（Section `708:32044`，2026-10-31，作者选定 44B，浅色 44E）：侧栏子会话的 agent 和模型、第二层缩进和连线、agent 自带的 subagent（v1.109），作者看过再实现
  - [x] 实现（2026-11-01，PRD v1.111）：`wavi` 入口和命令、能力表扩到 19 家、三档送达和两道检查、两层与上限、快照 worktree、不提醒用户、侧栏第二层和模型；删掉 `mcp-server.ts` / `mcp-config.ts`
  - [x] 测试（2026-11-01）：e2e `dispatch.spec.ts` 重写（9 个，假 agent 在 shell 里跑 `wavi`），单元测试 `src/shared/dispatch.test.ts`、`src/main/dispatch/{requests,broker}.test.ts`、`handler.test.ts`、`typing.test.ts`、快照 worktree
  - [x] 真 agent 跑一次（2026-11-01，PRD §6.14 v1.111）：Claude（Haiku）派给 Codex 和 Grok（快照），Grok 派给 Claude；Claude 收件箱、第二档打字送达都走通，修了 Grok 信任对话框被当成一轮结束。Codex 服务商 503，Codex 自己做完任务、`wavi report` 没看到
- [ ] leader 会话（PRD F21 v1.198，Figma 81，2026-11-13 定）：项目里一个 Claude / Codex 终端会话做统一入口，派活、接管用户的会话、收报告、只把要用户决定的事交给用户，自己不改代码
  - [x] 数据、命令和启动参数（2026-11-13）：workspace.json 的 `leaderSessions`、设置 `dispatch.leader`（默认关）、`wavi ls --all` / `wavi adopt` / `wavi tell`、`wavi ls` 分开写等权限和等回答、leader 能读本项目任一会话、接管走确认条、leader 的子会话简报写「有问题写在回复里」、报告叫醒的一轮不提醒；Claude 加 `--permission-mode default --disallowedTools Edit Write NotebookEdit MultiEdit`，Codex 加只读权限 profile（`$CODEX_HOME/config.toml` 有 `sandbox_mode` 时 `leaderCheck` 报出来）；单元测试 `dispatch.test.ts`、`handler.test.ts`、`reports.test.ts`、`bridge.test.ts`、`workspace-model.test.ts`、`workspace-file.test.ts`、`saved-runs.test.ts`、`typing.test.ts`、`controller.test.ts`、`src/main/dispatch/leader.test.ts`、`validate.test.ts`
  - [x] 界面（Figma 81，2026-11-13）：设置 · 自动化 · 派活的「leader 会话」开关、新建会话面板「作为 leader」（当前目录、只 CLI、智能体菜单只列能当 leader 的，不能选的写 `<版本> · <原因>`）、项目 ⋯「新建 leader…」、侧栏第三行 `leader · <分支>`、确认条的「接管」行和 `想开 N 个会话 · 接管 M 个`、会话头 `leader · 本小时叫醒 N 次`、总览 tell 的「等你回答」、派出的会话的 Split 图标改 text-primary；e2e `dispatch.spec.ts`「leader 会话」一组，截图在 `test-results/dispatch/leader-*`
  - [ ] 真 agent 跑一次（Claude、Codex 各一次 leader）
- [x] 协作队伍默认折叠（PRD v1.243，Figma 111G / 111H / 111I · 111E / 111F · 111′A–D，2026-11-25 定）：主对话的成员（子会话、subagent、队友、workflow）收成一行折叠行，点开展开一层，选中底色罩住整组
  - [x] ① `src/shared/session-group.ts` + 桌面侧栏（折叠行、整组选中、⌘J 展开、`expandedGroups` 持久化）
  - [x] ② 看板 · 进度：主对话卡片的成员摘要和展开列表（`src/renderer/overview/CardMembers.tsx`、`members.ts`，折叠状态与侧栏共用 `expandedGroups`）
  - [x] ③ 手机（2026-11-25）：`RemoteSession.parentId` / `group`（`src/shared/remote.ts`，加字段，旧手机忽略、旧 Mac 不发）由 `remoteGroups`（`src/renderer/remote/model.ts`，用侧栏的 `groupsOf`）算好；会话列表和看板卡片折叠，展开状态按设备记（`@AppStorage` `group.expanded`）。手机端只在测试宿主里渲染截图核对过，没在连着 Mac 的真会话里看过
- [ ] agent 自带的 subagent 只显示、不接管（PRD F21 v1.66 改，v1.109 改为读文件）：在所在会话下列出 subagent 的任务、模型和状态，不变成 Wavi 会话；状态来自 hook 的 `agent_id` / `SubagentStop`，名字、类型、模型、上一级读 agent 自己的 `subagents/agent-<id>.meta.json`（做法参照 yetone/magpie @ d714c42 `internal/sessions/subagents.go`）
  - [x] 实测 Claude 2.1.316 的 subagent 文件（2026-10-31，PRD §6.14 v1.109）
  - [ ] 实测 Codex 0.165 `spawn_agent` 的 rollout（`thread_spawn.parent_thread_id`）：2026-10-31 服务商对 `gpt-6-sol` 返回 503，阻塞
  - [x] Figma 第 44 节出稿（同 F21 重做），作者 2026-10-31 选定 44B
  - [x] 实现 Claude（2026-10-31）：读 meta 和模型、和 Wavi 子会话共用一棵树（`src/main/hooks/subagents.ts`、`src/renderer/sidebar/SubagentRow.tsx`）；单元测试用 2.1.316 的 meta 样本，e2e 走真实 hook 链路
  - 原计划：~~学 cmux 用 tmux 假命令接管成侧栏会话~~：agent teams 仍是实验功能，Claude 发出的 tmux 命令没有文档，只有 Claude，队友没有自己的 worktree，跨厂商派活由 F21 做。cc#24122（96 👍）、cc#24189（74）、cc#26572
- [ ] 手机提醒：“等你处理”推到 Bark / ntfy / 飞书 / 企业微信机器人，设置里打开、默认关闭；给不装 F22 手机应用的人用（装了的走 F22 的推送）。cc#29438（69 👍）、cc#28765（44）、Superset Mobile（Product Hunt 当日第一）
- [ ] 读 `claude agents --json`，把 Claude 自己在后台开的会话（会自己建 worktree、开 draft PR）也显示到总览

暂不做（追竞品清单，PRD §1.2 不追；单条需求票数也低）：Linear / Jira 接入、SSH / 云 VM、自动合并。多仓库工作区 2026-10-24 改为要做，见下面“借鉴 T3 Code”；手机 App 2026-11-01 改为要做，见下面“F22 手机远程”。

## 进行中：借鉴 T3 Code（2026-10-24 定）

来源：2026-10-24 读了 T3 Code（pingdotgg/t3code @ d53873b6）的源码、issue 和 discussion，结论见 PRD v1.68。按下面的顺序做；每一条都写了它做到哪一步、Wavi 怎么做。

1. 一键提交 / 推送 / PR（PRD F16 v1.68）。T3 是一个按钮按 git 状态换文字，一路跑完提交、推送、建 PR，提交说明和 PR 正文由小模型写、不提示花额度；stacked PR 只读 GitHub 原生的 stack。
   - [x] 一期（2026-10-24，PRD F16 v1.68）：Git · 变更的按钮文字跟着状态走（有未提交改动 →「提交、推送并创建 PR」，已有 PR 时为「提交并推送」；没有未提交改动、有没推送的提交 →「推送并创建 PR」/「推送」；没有可做的 →「打开 PR #N」）。面板多一段「提交」：勾选文件、编辑提交说明，提交前看得到会写进去什么；然后按顺序提交 → 推送 → 创建 PR，每一步写明进度，git hook 失败时显示它的输出；远程分支有本地没有的提交时写明原因、不推送。主进程 `commitWorktree` / `pushBranch`（`src/main/pull-requests.ts`），按钮逻辑 `ship-model.ts`（2026-10-27 删除；现在是 `src/shared/ship-chain.ts`，`exit-model.ts` 是适配层，PRD v1.170）；测试：`src/main/pull-requests.test.ts`（真实 git 仓库：只提交勾选的、hook 失败带输出、冲突 / 基线 / 分离 HEAD 拒绝、被拒的推送）、`ship-model.test.ts`（2026-10-27 一起删除）、e2e `pull-requests.spec.ts`「提交并推送」（现在是「提交并推送到 PR #13」那条），两种主题截图 `test-results/pull-requests/ship-sheet-*.png`
     - ~~Figma 补面板的「提交」一段和按钮的几种文字（现在沿用 22A 的组件）~~（面板 v1.78 取消；提交… 和链路按钮的文字画在 Figma 73B / 73F，2026-11-10，待作者确认）
   - [x] 二期 AI 写（2026-10-24，PRD F16 v1.68）：面板里「AI 写」/「AI 写标题和正文」另起一次本机 Claude / Codex（默认 Haiku），写好填进框里；悬停写明模型和额度，谁来写、模型和“打开面板时自动写”（默认关）在设置 · 自动化 · PR。`src/shared/ship-writer.ts`、`src/main/pr-writer.ts`；测试 `ship-writer.test.ts`、`pr-writer.test.ts`（假 claude / codex，只在测试目录里找 CLI）、e2e「提交并推送」里点一次 AI 写
   - [ ] 三期：stacked PR。会话基于另一个会话的分支开出来时，PR 的 base 就是那个分支；图谱画出 stack；合并 stack 用 GitHub 的接口；级联 rebase 先用 merge-tree 预检
   - [ ] 非 GitHub 主机（仍在上面的“先访谈再定”）
2. [ ] 引用会话（T3 的 `@thread`）：⌘K「引用会话…」或把侧栏的会话拖进终端，往输入行插一段引用、不按回车；wavi MCP 加 `read_session`，只能读被引用过的会话；没装 MCP 的 agent 改为贴一段摘要（最后一条消息、diffstat、检查结果，限长）
3. [ ] fork 会话：从最新处 fork 成新会话（`claude --resume <id> --fork-session` / Codex 的 fork），对话历史完整带过去；开新 worktree（未提交改动用 `git stash create` 带过去；作者 2026-10-24 定）。fork 出来的是一个普通会话：出现在侧栏原会话下面，不分屏、不自动切过去，用户点开后和其他会话一样占满终端区域（作者 2026-10-24 定）。T3 fork 出来的线程和原线程共用一个 worktree
4. 小补丁
   - [ ] 收件箱：snooze（隐藏到需要你时，要批准、要回答、出错时提前冒出来）。不做 3 天自动收起
   - [x] PR 已合并时提示可以归档（2026-11-10，合入链路 v2）：Git · 变更 的状态行写「已经全部合并到 <base>」，主按钮「归档…」，⌘K 也列；只提示，不自动归档
   - [ ] 额度用完：设置 · 自动化加「额度恢复后自动继续」，默认关；snooze 到重置时间。以后：换一个账号继续（T3 也还没做）
5. [x] 定时任务（2026-11-09，PRD F24 v1.165，Figma 67′ `1058:46205`）：侧栏底部「定时任务」/ ⇧⌘T / ⌘K 打开弹窗；开新会话（新 worktree、智能体 · 界面 · 模型 · 权限、首条消息在命令行上）或发给已有会话（空闲才发，最多挂一条）；间隔 · 每天 · 工作日 · 每周 · 一次，错过了只补最近一次；前置检查、额度用完、上一次还在跑时跳过，连续 3 次失败暂停；没改动自动归档；⌘Q 后由 PTY 守护进程到点 `open -g -j` 后台打开 Wavi（不做 webhook）；`wavi schedule` 走确认条、7 天到期；Claude 的 `/loop` 只显示。纯逻辑 `src/shared/schedule.ts`，调度 `src/main/schedules/`（`schedules.json`，main 唯一写者），守护进程 `src/pty-daemon/wake.ts`，执行和界面 `src/renderer/schedules/`。测试：`schedule.test.ts`、`main/schedules/scheduler.test.ts`、`pty-daemon/wake.test.ts`、`renderer/schedules/*.test.ts`、`dispatch.test.ts`（wavi schedule）、`normalize.test.ts`（session_crons），e2e `schedules.spec.ts`（建任务、立即运行开出「定时 · 分支」会话且命令行带 `--permission-mode acceptEdits -- <消息>`、发给已有会话、/loop 标记，两种主题截图 `test-results/schedules/`）
   - [ ] 打包版实测：⌘Q 后到点由守护进程后台打开 Wavi 并跑完（开发版不会被打开，下次启动按「错过了」补）
   - [ ] e2e 没覆盖：`wavi schedule` 的确认条（只有解析的单测）、到点触发（只测了立即运行；到点的判断在 scheduler 单测里用假时钟测）、自动归档
   - [x] CLI 会话的权限按 agent 列（2026-11-17，PRD v1.205）：`src/shared/agent-launch.ts` `CLI_PERMISSIONS`；Claude、Codex、Cursor、Grok、Pi 按 `--help` 实测，其余 14 家按文档 / 源码，没在真 CLI 上跑过；Droid、Auggie 暂时只有「默认」
6. [ ] 多仓库项目（必须做，单独设计）：先读社区 fork LoganRupe/t3code 的 `multi-repo-workspaces` 分支和 t3code#7041（▲85）、#15752，再出方案。方向：一个项目包含多个仓库；会话的工作目录是一个工作区文件夹，每个选中的仓库各开一个 worktree，按原来的相对位置摆放；变更、合并、PR 和冲突雷达按仓库分组
7. [ ] 原生适配更多 agent（作者 2026-10-24 定，取代原来的“在一个窗口里让 agent 来回切换”：同一个窗口里开 Claude / Codex、切换、分屏都已经有了，中途换 agent 不做）：现在新建会话只能选 Claude 和 Codex，要加上 OpenCode、Grok、Pi、Gemini、Qwen 等，能加的尽量都加；只接原生 agent 用它自己的模型（作者 2026-10-24 定：DeepSeek、Kimi、GLM 这类“Claude Code 换接入地址”不做，用户自己用 CC Switch 切）。底线：和 Claude / Codex 一样，在新建会话面板里选了就能直接启动。做到多深（作者 2026-10-24 定，依据是读完 Orca、cmux、Superset、T3 Code、Vibe Kanban 的实现和各家 CLI 的接入口）：
   - [x] agent 抽成一张能力表（2026-10-24，`src/shared/agents.ts`，19 家：命令、安装命令、首条消息、续上对话、模型、状态来源；`AgentKind` = 这些 + 终端）。只认 Claude / Codex 的功能（派活、额度、后台审阅、一题多解、发送协议的占位符）改成显式判断，其他 CLI 用通用发送参数
   - [x] 终端状态协议 OSC 7501（2026-10-24，PRD §6.15）：`src/shared/program-status.ts` 解析 rev 0.4 的根记录，状态桥在输出流上立即回答 `OSC 7501 ; ?`（早于 DA1），报告进状态机；OpenCode 2、Grok、Crush、Goose、Pi ≥1.1 不注入就准确。真 Grok 1.0.67 实测：问答后报出 blocked / permission。不发的 CLI 看标题转圈（估计）
   - [x] ① 底线（2026-10-24）：新建会话的智能体菜单里选（Figma 24A，按项目记住），在 worktree 里直接启动，能续上之前的对话（有 hooks 的按 id，其余“续上这个目录里最近的”），能带首条消息的带上；设置 · 智能体（25B）列已安装（版本、状态准确 / 估计）和没装的安装命令
   - [x] ② 准确状态（2026-10-24，PRD §6.15）：Gemini（system-defaults 文件 + `--skip-trust`）、Qwen（system-defaults 文件）、Pi（`-e` 扩展 `resources/hooks/wavi-pi.js`，真 Pi 0.84.1 实测能加载、报 SessionStart / SessionEnd）每次启动注入 hooks；OpenCode 2 的插件跑在共享后台服务里注入不到，改走 OSC 7501（同样准确，但没有“当前在做什么”的工具细节）。测试：`cli-normalize.test.ts`、`cli-adapters.test.ts`、`program-status.test.ts`、`agent-launch.test.ts`、`agents.test.ts`，e2e `more-agents.spec.ts`（假 opencode 问 OSC 7501、报 working / blocked，两种主题截图 `test-results/more-agents/`）
     - [ ] Gemini、Qwen、OpenCode 和其余各家在真 CLI 上走一遍（本机没装；花额度的步骤列进“待作者手动确认”）
     - [ ] 权限栏（在 Wavi 里批准）：Gemini 的 hooks 不能批准；Qwen 要在对话框画出来之前答；OpenCode 插件可以 `permission.reply` 但注入不到。暂时都在 TUI 里答
     - [ ] Copilot CLI、Cline、CodeBuddy 的 hooks 以后看；Copilot / Cursor / Antigravity 的目录信任每个新 worktree 问一次（没有不写全局配置的办法）
   - [ ] Kitty 键盘协议：Copilot、OpenCode、Grok、Droid、Pi 用它区分 Shift+Enter 和 Enter，Wavi 现在关着（PRD §6.3），先实测这几家能不能换行
   - 不做：Grok 的准确状态（只能在 worktree 里放项目级 hooks 再加 `--trust`，会写 Grok 自己的信任列表，算写用户全局配置），Grok 只做 ①；③ 全功能（MCP 派活、额度、审阅）等有人要再做；iFlow（已停服）、社区版 grok-cli、Trae（是 IDE）
   - [x] Figma 先画新建会话面板的 agent 选择（现在是 Claude Code / Codex / 多个三段，放不下十几家）和设置里的 agent 列表，作者审过再写界面。2026-10-24 画了第 24 节 `412:16282`（24A 智能体菜单 · 24E 浅色；24B 多个待重画，24C 被 25B 取代，24D 接入地址作废）和设置的智能体页（25B），待作者确认

8. [x] 设置去掉分隔线（作者 2026-10-24 定，2026-10-24 完成）：行与行之间、导航和内容之间、输入框和按钮的描边、外观页预览框都不画线，分组靠留白和分组标题。Figma 第 25 节 `416:17440`（25A 外观 · 25B 智能体 · 25C Worktree · 25D 自动化 · 25E 关于 · 25F 浅色，作者已确认）。行高 40、分组间距 40，输入框 / 按钮 / 开关 / 预览框 / 字体菜单的分组线都去掉；只留主题色板选中时的一圈和弹窗外沿
9. ~~同任务多解（原一题多解）改从对话里发起（作者 2026-10-24 定方向、2026-10-25 定细节，2026-10-25 完成，PRD v1.69）：会话头「…」/ ⌘K / 「会话」菜单、终端右键（新加：复制 · 同任务多解… · 全选）、出计划时终端下方那条，都叫「同任务多解…」，⇧⌘N；弹框任务取选中的文字、计划或说过的话；原会话不算一份，几份都开新 worktree、基于原会话的分支，所有已安装的智能体都能选，侧栏缩进在原会话下；都停下后合成一条汇报送给原会话（Claude 收件箱 / `codex queue`，别家点「送进去」）；去掉新建会话面板的「多个智能体一起做」。Figma 第 26 节 `425:19405`（26A–26J）。还没做：汇报只在 Claude / Codex 会话上自动送达；说过的话不跨重启；真 CLI 上没跑过（e2e 用假 Claude / Codex）~~（v1.274 删除：作者认为没用）

不做：中途换 provider（作者 2026-10-24 定）；消息排队（原生 TUI 本来就能排队，最多补“⌘Q 后排着的消息由 Wavi 补发”）；桌面上的聊天界面（手机上的见 F22）。

## 进行中：架构审阅修复（2026-11-06 定）

- [x] 批次 1 · 用户看得到的故障：GUI「总是允许」过滤 `setMode` / `userSettings`（`src/main/gui/claude-stream.ts`）；reattach 后重启的终端（`src/renderer/terminal/session-terminal.ts`）；空闲标题自愈只对 Claude（`src/shared/session-state-machine.ts`）；合并前测试可取消、和归档脚本互不打断（`src/main/repo-scripts.ts`）；登录 shell PATH 不被后台任务卡住（`src/main/agents-installed.ts`）；审阅 diff 用 `core.quotePath=false`（`src/main/git-graph.ts`、`background-review.ts`）
- [x] 批次 2 · 低风险小修：同 id 重复启动时旧的超时不再杀掉新进程（`src/main/pty/late-spawn.ts`）；adopt 时保留上报的 agent（`src/main/hooks/bridge.ts`）；长写入按帧发给守护进程、不超过帧上限（`src/main/pty/validate.ts`）；AI 写的进程随退出清理、退出开始后不再启动（`src/main/pr-writer.ts`）；ACP 报错用 agent 名（`src/main/gui/host.ts`）；拖动时保存合并为每 100 ms 一次、退出时最后一份立即写盘（`src/renderer/state/persistence.ts`、`src/main/workspace-store.ts`）；冲突雷达复制 index 改异步（`src/main/conflict-radar.ts`）
- [x] 批次 3 · Ship：推送失败后重试只推送 base（`ship.pushBase`，`src/main/ship.ts`）；`committed` / `pushRefused` 由 main 返回，网络失败不再提示「改为创建 PR」、提交前被拒时重试照样提交勾选的文件（`src/renderer/pull-requests/ship-runner.ts`，新增 `ship-runner.test.ts`）
- [x] 批次 4 · IPC 边界：文件视图和仓库脚本的 IPC 只接受工作区里的目录（`isWorkspaceDir`，`src/main/worktree-files.ts`、`repo-scripts.ts`）；「用默认编辑器打开」不再运行脚本和应用包：可执行脚本用默认文本编辑器打开，应用包和二进制文件在 Finder 中显示；新项目、新 worktree 立即保存给 main；hook token 的同用户信任模型写进 CLAUDE.md
- [x] 批次 5 · 边界检查落地：`npm run check` 跑 `lint:deps`（dependency-cruiser，`.dependency-cruiser.cjs`：shared 只依赖自己、不用 node 内置模块，renderer 只经 `window.tr`、不用 node 和 Electron，main 没有界面代码，pty-host / 守护进程独立——守护进程共用 main 里两个只依赖 node 的模块，没有运行时循环依赖），原有的 11 个运行时环都拆掉了（终端的链接、右键菜单、Run 改由 `terminal/handlers.ts` 交给终端）；样式里间距、圆角的字面 px 和十六进制颜色用 `src/renderer/styles/token-usage.test.ts` 按文件计数，只许减少（当前 24 个文件 91 处），新文件不许有
- [x] 批次 6 · 进行中的事跨重载（PRD v1.137；原计划「迁到 main」放弃：会话状态和往终端打字都只在 renderer，迁过去要先搬状态机和发送协议）：没走完的自动修复、Ship 出口块、派活的确认条和汇报随 workspace 文件保存（`src/shared/saved-runs.ts`，renderer 用 `addSnapshotPart` 交出自己的那份），重载后接上；自动修复的开关和次数仍按 v1.65 重置。e2e：`dispatch.spec.ts`、`merge-chain.spec.ts` 在等「开始」和出口块打开时重新加载
- [x] 批次 7a · 每个 agent 一致（不涉及界面，PRD v1.138）：自动修复交给带 hooks 的 CLI 会话或任何 GUI 会话（`fixAgentIn`，PR 行同一个），30 分钟没有一轮结束的信号就停下；按钮和消息按 agent 自己的名字（`shortAgentName`，派活「没装」的报错也对了）；hook socket 的 agent 名单从 `AGENT_SPECS` 派生，去掉只走 OSC 7501 的 OpenCode。未实测：Gemini CLI、Qwen Code、Pi、ACP GUI 会话的自动修复
- [x] 批次 7b · 会话右键和 Worktree「更多」的「在此新建会话」列出全部 agent（PRD v1.140，Figma 58C）：已安装在前、没装置灰在后（点了打开 设置 · 智能体），列表固定高度 300 可滚动，「终端」固定在下面；两处共用 `hereMenu` / `hereChoice`（`src/renderer/new-session/model.ts`），菜单组件新增分隔线、置灰可选项和子菜单的固定底部（`ui/MenuHost.tsx`）。e2e：`sidebar-projects.spec.ts`
- [ ] 批次 7c · 各家 CLI 的就绪画面和状态规则写进 `AgentSpec`（现在非 Claude 一律用 Codex 的就绪正则，标题自愈只有 Claude / Codex）：要先在真 CLI 上实测（本机只装了 Pi）
- [x] 批次 8 · git / 子进程调用收敛到 `src/main/git/run.ts`：起进程、喂 stdin、限时、限输出、退出码和 git 的基础环境（从不弹凭据提示、补 Finder 缺的 PATH）、fetch / push 的 ssh 环境、进程组清理都只有一份；12 个模块各自的超时、输出上限、环境（不拿可选锁、字面路径、不开编辑器）和报错措辞作为参数保留；git 原语已从 PR 功能文件移出，gh 运行器（`gh`、`detectGh`、限流状态）和 `branchInfo` / `uncommittedFiles` / `prTemplate` 仍在 `pull-requests.ts`、ship 和 AI 写还从那里引入，`ship.ts` 的 `gitCapped`（只留开头的截断）也还自己起进程，待后续收进来。限流仍各管各的（冲突雷达、Worktree 列表）

## 进行中：F23 GUI 会话（2026-11-05 定）

- [x] 调研：闭源产品 UX、开源项目源码、来源标签和额度（PRD v1.125）
- [x] Figma 49 / 49′ / 49″（作者看过 48 后改为新建时选定；49′ 是 unslop 打磨后的版本；49″ 接上 ACP、确认卡片不连输入框）；48 未选；作者 2026-11-05 定稿 49″、「界面」默认 GUI
- [x] 实测 Claude `-p` stream-json、Codex app-server、Grok / Cursor 的 ACP 握手（PRD §6.17）
- [x] 启动 agent 前清掉继承来的 `CLAUDE_CODE_ENTRYPOINT` 和 Claude 桌面版的代理地址（`src/pty-host/env.ts`）
- [x] 三种协议到对话的转换（`src/main/gui/claude-stream.ts`、`codex-app-server.ts`、`acp.ts`，共享 `src/shared/gui-chat.ts`）
- [x] 守护进程托管 GUI 会话进程（`welcome.pipes`，协议版本不升；旧守护进程时由主进程托管）：`src/pty-host/pipe-host.ts`、`pipe-sessions.ts`，`src/main/pty/pipes.ts`
- [x] 主进程 GUI 会话宿主：三个驱动、重新接上 / 续上 / 排队 / 归属、IPC 校验、Codex / ACP 的状态事件、派活报告送进 GUI 会话（`src/main/gui/`）
- [x] renderer：`Session.ui` / `newSessionUi`、新建会话面板「界面」一行（含 amp-acp 检测；Pi 自 v1.158 不要适配器）、聊天视图（`src/renderer/gui/`）、`session-io` 对 GUI 会话的路由
- [x] e2e `gui-session.spec.ts`（真实 app + 假的 headless Claude，7 个）；`more-agents`、`no-dead-ends` 两个 TUI 用例在面板里选 CLI
- [x] 独立 code review 的 8 个问题（中 5、低 3）都已修：孤儿进程、重启后接上没看过的 GUI 会话、旧守护进程下 Claude 的状态、超长行不再断开守护进程连接、重新接上时不再重复弹已回答的确认、JSON-RPC id 撞号、已退出的进程不再标成就绪、流式只发最后一段
- [x] 真 Claude 冒烟（Haiku，作者 2026-11-05 同意）：回复、权限卡片允许后写入文件、侧栏 1 s 内变「等你确认：编辑 a.txt」、总览计数、标题由 Claude 起名、transcript 全部 `entrypoint: wavi`；顺带修了选择器把实际模型 id 显示成 Default、权限卡片显示绝对路径
- [x] Figma 50 和实现（PRD v1.126）：对话流从上往下排、按普通聊天滚动（v1.129 去掉了发出后钉到顶部），超过一屏时滚到底最后一块下面留 120（同 Claude 桌面版，作者 2026-11-06 定，未出 Figma 稿）；图片附件 64 缩略图；输入框换成 Tiptap，列表 / 引用 / 代码块 / 粗斜删 / 行内代码，「格式」工具栏和选区浮条，发出去的是只在有格式处加标记的 Markdown（`rich-text.ts`）；e2e `gui-session.spec.ts` 加到 13 个
- [x] Figma 51 和实现（PRD v1.127）：头像（51A）、你的消息按 Markdown 显示、设置 · 外观 ·「对话」（头像、宽度四档、字体、字重、字号）、对话不透明度、窗口材质（液态玻璃 / 磨砂玻璃）和窗口底层不透明度；e2e `gui-session.spec.ts` 15 个、`settings.spec.ts` 加一个
- [x] 窗口材质加回「实色」（PRD v1.139，Figma 57）：材质三选一，实色时窗口不透明、配色压到 11–13:1（深色卡片 `#1f1f1f` / 正文 `#d5d5d5`，浅色 `#f6f6f6` / `#2e2e2e`），全屏保持实色，启动画面第一帧就是实色；单元测试 `settings.test.ts`、`appearance/map.test.ts`、`appearance-form.test.ts`；构建版里截图核对过深色 / 浅色实色和设置页（2026-11-07）
- [x] Figma 52 和实现（PRD v1.130）：输入框一行（「+」· 文字 · 发送），框下「格式」、选择器和 context 圆环，点圆环看 context 和当前 agent 的额度（行样式同设置 · 额度，共用 `session-meta/UsageRows`）；GUI 会话的会话头去掉 context 和额度；@ 按钮去掉；e2e `gui-session.spec.ts` 17 个
- [x] Figma 54 和实现（PRD v1.132）：消息悬停出现复制 / 编辑和时间，代码块和工具输出可复制；Claude 会话改之前的消息重新问（`--resume-session-at` 重开，读历史只取 transcript 当前分支）；输入框下一行离底边改为 8；e2e `gui-session.spec.ts` 19 个
- [x] Figma 56 和实现（PRD v1.133）：所有 agent 的选择器用同一套名字——权限（询问 / 接受编辑 / 自动）、「计划」开关、推理强度（低 … 最高）；Claude `permissionMode`、Codex `approvalPolicy` + `approvalsReviewer`、Grok 启动参数（换档重开进程）、其余 ACP agent 由 Wavi 替你回答改文件的请求；ACP 的推理强度按 `thought_level` 和常见 id 认、分组选项展开、agent 的 plan 模式归到「计划」；e2e `gui-session.spec.ts` 20 个，host 测试加通用 ACP 和 Grok 重开；权限和计划随会话存进 workspace.json，重新接上或重开时 agent 从这一档开始（Claude `--permission-mode`、Codex 每轮的审批设置、ACP 由 Wavi 回答、Grok 启动参数），界面显示的就是它在跑的档
- [x] Wavi 启动的终端和 agent 用 macOS 系统代理（PRD v1.134 / §6.18）：环境里没有代理变量时读 `scutil --proxy`（PAC 用 Electron 解析），每分钟刷新；去掉代理变量启动后真 Grok GUI 会话能回复
- [x] 思考行只在有文字时出现（PRD v1.136 / §6.17）：所有 agent 空的思考不生成（手机远程同一个解析器）；Claude ≥ 2.1.94 启动时加 `--thinking-display summarized`；进行中的「思考中」透明度往复；e2e `gui-session.spec.ts` 21 个
- [x] 数据丢失和显示 bug（2026-11-07，作者看过审查后定「先修 bug 和数据丢失」，只用现有样式）：重开 Claude 会话后 `/cost` `/context` 等本地命令的输出不再消失（实测 `-p` 实时是 synthetic 文字、transcript 是 `<local-command-stdout>`）；Codex `turn/start` 被拒、ACP prompt 出错或被拒时对话流写出原因（Codex 的最终 `error` 不重复）；Codex MCP / dynamic 工具的结果和错误进输出；ACP 计划一项一行、每轮一行；ACP 载入历史时一条消息不再拆成多个气泡；Codex 历史按 `Exit code` / `Process exited with code` 判工具成败；工具输出去掉终端转义码（模型里保留）；回复、气泡、计划卡片的 Markdown 跟随「对话 · 字号」（文件预览的同权重规则在打包后排在后面、一直盖住了它们，main 上 e2e「reads like a chat」原本就失败）
- [x] 第二阶段 · 字号体系、输入框、列对齐、空会话（PRD v1.146，Figma 59J / 59J′ / 59G）：标题、代码、工具行、思考行、表格、卡片明细和排队消息都按「对话 · 字号」的比例；对话自己的 Markdown 样式（不再借文件预览的）；输入框和编辑框一圈细线、输入时加深；消息列等于输入框宽度，头像挂在列外；新会话 agent 图标和名字在输入框上方、一起居中；e2e `gui-session.spec.ts` 加空会话和列对齐的检查
- [x] 第二阶段 · 工具行和命令输出的颜色（PRD v1.147，Figma 59J）：工具行是「图标 · 中文动词 · 目标」，Claude 的工具、Codex（Bash / Edit / WebSearch）和 ACP 的工具类别一张表（`model.ts` `TOOL_WORDS`），其余工具（MCP、agent 自己的）是扳手加工具原名；状态图标只在运行、等你确认、出错时代替工具图标；思考行同样式；展开的输出按 SGR 着色（`ansi.ts`，`--term-*`），复制仍是纯文字；e2e `gui-session.spec.ts` 22 个
- [x] 第二阶段 · 命令的整条文字和退出码（PRD v1.148，Figma 59J）：工具项加 `input` / `exit`（Claude Bash、Codex app-server 和 rollout）；失败的命令行尾 `exit N`；展开的输出从 `$ 命令` 开始；e2e `gui-session.spec.ts` 检查 `$ 命令` 一行
- [x] 第二阶段 · 多文件 diff（PRD v1.149，Figma 59J）：工具项加 `files`（Codex `fileChange`、ACP 多个 diff），`diff` 保留为第一个文件；共用的 `fileDiffs`（`transcript-chat.ts`）替换三处各自的计数和截断；展开后每个文件一块（`DiffBlock.tsx`），行尾是合计
- [x] 第二阶段 · 任务清单（PRD v1.150，Figma 59J）：工具项加 `todos`（Claude TodoWrite、Codex `turn/plan/updated` 和 rollout `update_plan`、ACP `plan`，ACP 的计划从系统行改为 `Plan` 工具行）；最新一份未完成的清单在输入框上方成卡片（`Todos.tsx`，选取逻辑 `model.ts` `currentTodos`）；对话流里「任务 · N 项」展开同一份清单；e2e `gui-session.spec.ts` 加任务卡片（23 个）
- [x] 第二阶段 · 确认卡片的 diff（PRD v1.151，Figma 59I）：权限请求加 `diff`（Claude Edit / MultiEdit / Write，超过 200 行不带；Codex 文件审批按 `itemId` 找 fileChange）；卡片里用 `DiffBlock`，最高 200；e2e `gui-session.spec.ts` 加 Edit 确认卡片（24 个）
- [x] 第二阶段 · 「/」菜单分组（PRD v1.152，Figma 59H）：`GuiCommand.kind`；Claude 读每轮 `system/init` 的 `skills` 标记命令（第一轮前没有这份名单，全部算命令）；ACP 都是命令；菜单「命令」「Skills」两组，显示参数提示；e2e `gui-session.spec.ts` 检查两组和按键顺序
- [x] 第二阶段 · 子 agent 原处展开（PRD v1.153，Figma 59J）：文字 / 思考 / 工具项加 `parent`，工具项加 `ms`；Claude 实时流里带 `parent_tool_use_id` 的消息挂到 Agent 行下（transcript 里没有父 id 的照旧丢弃）；`feedBlocks` 按 `parent` 分组，Agent 行运行中展开、完成后收起，行尾用时；Codex `collabAgentToolCall` 成一行「子 agent」（按生成的类型，未实测）；e2e `gui-session.spec.ts` 加子 agent（25 个）
- [x] 第二阶段 · 独立 review（architecture-reviewer，7 条全部属实已修）：Codex 一次改多个文件的确认卡片列出每个文件并保留理由（权限请求加 `files`）；`lineDiff`、`rel` 移到 `transcript-chat.ts`，Claude 转换器不再依赖 ACP 模块；计划行之后仍能找到「等你确认」的工具行；Codex 的改动缓存在改完、确认后和一轮结束时清掉；`model.ts` 只给图标名；发给手机的条目去掉整条命令。作者 2026-11-07 定：两轮之间保持 52（悬停操作行留位，v1.132）；Codex rollout 的 `update_plan` 读成任务清单、Codex 审批没有理由时显示文件路径，两处都保留
- [x] 后台任务通知和分割线（PRD v1.154 / v1.155，作者 2026-11-08 报告）：`<task-notification>` 用户行解析成一行系统文字「后台任务「名字」已完成」（`transcript-chat.ts` `taskNotice`）；对话 Markdown 的 `---` 只留空白、表格只留表头一条线
- [x] 对话卡片的圆角跟随位置（作者 2026-11-08 报告）：`GuiPane` 用上 `paneCorners` 算好的圆角，贴着窗口角的角和终端卡片一样，全屏时为直角（隐藏侧栏时四个角都是）；e2e `gui-session.spec.ts` 检查侧栏显示 / 隐藏 × 全屏 / 非全屏（PRD v1.172 起被取代：所有卡片的角都是 10，`paneCorners` 已删。）
- [x] GUI 会话的标题（PRD v1.157，作者 2026-11-08 报告）：Claude GUI 的用户消息带 `origin: {kind: "human"}`（`claude-driver.ts`），斜杠命令 / skill 开头也会命名；Codex 读 `thread.name` 和 `thread/name/updated`，ACP 读 `session_info_update`，经 `DriverIO.title` → `agent-title`；单测 `host.test.ts`，真实 app 里 Claude（普通文字、skill 开头）、Grok、Cursor 都拿到了标题
- [x] Figma 65 输入框和空会话（PRD v1.158，分支 jacoy/gui-composer-65）：选择器进框、去掉「格式」按钮；模式一个列表（询问 / 接受编辑 / 自动 / 计划）；快速（Claude `supportsFastMode` + `apply_flag_settings`，Codex `priority` service tier）；空会话欢迎语「让我们在 <项目> 中开工吧」、滚轮换项目、模型菜单先选 agent；每个 agent 记住上次的选择（workspace.json `guiPicks`）；e2e `gui-session.spec.ts` 25 个、新 `gui-switch.spec.ts` 3 个；独立 review 9 条（Major 4、Minor 5）全部属实已修
- [x] 空会话的 agent 菜单列出每家的模型（PRD v1.159）：`src/main/gui/catalog.ts` 只握手不开对话（Claude `initialize`、Codex `model/list`、Grok ACP `initialize`、`cursor-agent models`、Pi `--mode rpc --no-session`），`gui.models` IPC；加载中 / 失败重试；Pi 列为已装（要 pi-acp）；本机五家实测、会话文件数不变
- [x] Pi 直接用 `pi --mode rpc` 做 GUI 会话（PRD v1.160，照 Paseo / T3 Code，不再要 pi-acp）：`src/main/gui/pi-rpc.ts`（事件、对话框、选择器、会话文件历史）、`pi-driver.ts`，权限扩展 `resources/hooks/wavi-pi-gui.js`；换模型 / 推理强度在同一会话上重启（rpc 的 `set_model` 会写 `~/.pi/agent/settings.json`）；pty-host 认得 Pi 的 `extension_ui_response`（重开不再问已答的）。测试 `pi-rpc.test.ts`、`host.test.ts`（假 Pi `fixtures/fake-pi.mjs`）、e2e `gui-pi.spec.ts` 5 个；真 Pi 0.84.1 + DeepSeek 在 app 里跑过一轮工具、换模型、停止、重开；独立 review 8 条（高 1、中 2、低 5）已修。没做：app 关着时接受编辑下的 edit 要等重新打开（同 ACP agent）
- [x] 派活的子会话开成 GUI（PRD v1.163）：`childUi`（`src/shared/dispatch.ts`）、`wavi run --ui`、`addBackgroundSession` 带界面、等「开始」的请求存界面；单测覆盖规则和存盘
- [x] GUI 派活可视化（PRD v1.166，Figma 68′）：`src/renderer/gui/Dispatch.tsx`（扇出图、派活条、报告卡和通知），`src/renderer/dispatch/view.ts`（两处共用的视图），`src/shared/dispatch.ts` 读回 `wavi run` 的回答、报告和通知；e2e `gui-dispatch.spec.ts`（假 Claude 真跑 `wavi run`，两种主题截图在 `test-results/gui-dispatch/`）
- [x] GUI 工具调用收成一行（PRD v1.168，Figma 70′B / 70C）：`src/renderer/gui/model.ts` 的 `stepParts` / `groupView`，`Feed.tsx` 的 `ToolGroup`；e2e 在 `gui-session.spec.ts` 的工具行一项。没测：运行中那一组的样子（转圈、后接正在跑的调用）只有单测，没在真界面截图；MCP 的摘要只写工具名（ChatItem 没有服务名）。
- [x] GUI 发出的图片留在消息上（PRD v1.169，Figma 71A）：`ChatItem` 用户消息加 `attachments`；`KeepImage`（`transcript-chat.ts`）由 `src/main/files.ts` `keepInlineImage` 实现，经 `DriverOptions.keepImage` 和读历史传进 Claude / Codex / Pi 的解析，ACP 发出时带附件路径、`session/load` 回放的图片块存成文件；`Feed.tsx` 复用输入框的 `Attachment`；e2e `gui-session.spec.ts` 粘贴一张图发出后气泡上方是 `sent-*.png`。没测：真 Claude / Codex / Pi / ACP agent 发图后的样子（只有假 Claude 和单测）；ACP 续上会话时的图片
- [ ] GUI 派活可视化没做 / 没测：派活条里关掉出错的那一件（Figma 68′D）；⌘↵ 开始；真 agent（Claude / Codex / ACP 各家）在 GUI 里派活跑一遍；子会话是 GUI 时的节点和报告（e2e 只测了 CLI 子会话）
- [x] GUI 会话的 context（PRD v1.164 / §6.17）：`DriverIO.context`，Claude 回复 usage + 结果里的窗口、Codex `thread/tokenUsage/updated`、ACP `usage_update`、Pi `get_session_stats`（解析在 `src/shared/session-meta.ts`）；真 app 测过 Claude / Codex / Pi，Grok 1.0.77 不报
- [x] 对话头像和单行气泡一样高（PRD v1.186）：`--avatar` = 8 + 行高 + 8、列两侧留「头像 + 12」至少 40（`src/renderer/gui/Chat.module.css`）；e2e `reads like a chat` 量了高度和对齐
- [x] 侧栏「额度」挪到「看板」下面（PRD v1.187，`src/renderer/sidebar/Sidebar.tsx`）；e2e `the sidebar’s 额度 opens 设置 · 额度` 量了上方顺序
- [ ] 没测：真 agent 下 GUI 派活方开出 GUI 子会话、子会话 `wavi report` 回到 GUI 派活方（只有单测）；GUI 会话不跑 setup 脚本（F4「准备」），派出的 GUI 子会话同样不跑
- [ ] Figma 65 没测：真 Claude / Codex 开着快速跑一轮（作者账户 `extra_usage_disabled`）；作者机器上空会话不显示 59G（新配置 + 真 Claude 复现不出，当时 app 是 main 构建、守护进程是 v0.14 分支拉起的，原因未确认）
- [ ] 第二阶段（作者 2026-11-07 定：输入框、对话字号体系、工具行 / subagent / skills 一起调研、一起出 Figma 稿，保持视觉统一）：对话不透明度低时和背景融在一起；shell 命令不显示 Claude 的 `description`、输出只留末尾 2000 字、运行中不流式；`system/init` 的 `agents` 没读、Codex 没有 `/` 菜单；Claude MCP 工具丢了服务器名；气泡里不显示发出的图片、agent 输出的图片丢弃；费用 / 用量 / 额度事件不进对话流
- [ ] Codex 的思考摘要：`turn/start` 带不带 `summary`（有模型收到会报错，openai/codex#31846），等作者机器上的 Codex 能连上后实测默认值和 `detailed`
- [ ] Codex 的「计划」（实验性 `collaborationMode`，要 `experimentalApi`，先实测）；用真 Grok 跑一轮「自动」「计划」；Kiro 和 Gemini、Qwen、OpenCode、Copilot、Kimi、Droid、Amp、Goose、Cline、Auggie、CodeBuddy、Pi 装上后握手实测它们上报的选项、会不会发权限请求
- [x] 回退 agent 改过的文件：Claude 用 `rewind_files`（v1.201，Figma 90G）
- [ ] Codex 会话的「编辑」（`thread/fork` 到这一轮之前，换 thread id，先实测）；编辑时带上原消息的图片附件；Codex、Pi、ACP 的回退
- [ ] v1.201 没测 / 没做：真 Claude 在 Wavi 里回退一次（只有假 Claude 的 e2e 和命令行实测）；`--resume` 之后旧消息的文件回退；Codex 的搜索结果列表（app-server 只给搜索词）、ACP 的 `resource_link`；版本切换只看一层（旧版本里再改过的消息不能再切）
- [ ] 没测：Codex、ACP 的真 agent（作者选只测 Claude）；Claude `--resume` 后的会话 id；真实中文输入法下按 ⏎ 选词不发送（只有单测和 ProseMirror 自己的组字保护）
- [ ] 和 49″ 的差别（实现时定的，待作者看）：「总是允许」不带命令后缀；没有 @ 补全（v1.130 起 @ 按钮也去掉，文件走「+」）；多题提问一次一题、非最后一题按钮叫「下一个」
- [ ] 没做：总览浮层里 GUI 会话不显示聊天；手机上的计划确认面板（数据通路已有，F22 v2 阶段 1 · 手机端 / Figma 100）；app 重启后没看过的 GUI 会话要等看到时才接上（手机打开也算看到，v1.161）；ACP agent 的状态事件 agent 字段暂报 `opencode`

## 进行中：F22 手机远程（2026-11-01 定）

iPhone 上用 GUI 操作 Mac 上 Wavi 里的会话（PRD F22 v1.112）。作者 2026-11-01 选定：自建手机端、Expo React Native（有 Apple 开发者账号，走 TestFlight）、Tailscale + 局域网、Mac 上 Wavi 开着。

- [x] P0 实测（2026-11-01，PRD §6.16）：transcript 结构和延迟（151 个 CLI 会话、`52-transcript-latency-lab.mjs`）；挂起 PermissionRequest 后从外部允许 / 拒绝 / 回答 AskUserQuestion、TUI 先答时 hook 不关（`30-hooks-lab.mjs bash`、`ask-answer`）；图片路径 PNG / JPEG / HEIC（`50-attach-lab.mjs`、`51-remote-image-lab.mjs`）；Codex rollout 结构
  - [ ] iPhone 经 Tailscale（`tailscale serve` HTTPS）和局域网（`ws://` + `NSAllowsLocalNetworking`）连 WebSocket：阻塞，Mac 上 Tailscale 是停止状态、手机没装；挪到 P3 开头真机测
  - [ ] Codex 的批准从外部怎么回答、真实 Codex 对话的 rollout：服务商 503，阻塞
- [ ] P1 Figma：手机端各屏 + 桌面 设置 · 手机，深浅两种主题；作者看过再写界面
  - [x] 出稿（2026-11-01）：第 45 节 `719:32350`，45A–45K（配对、会话列表、聊天视图、工具详情 diff、权限、提问、照片、新建会话、Git · 变更、出口进度、桌面 设置 · 手机），45B / 45C / 45E / 45I / 45H / 45K 有浅色版
  - [x] 作者确认（2026-11-01）
- [x] P2 Mac 端（2026-11-01，PRD v1.113）：`src/main/remote/`（`server.ts` WebSocket 服务、配对和认证，`crypto.ts`，`devices.ts`，`feed.ts` transcript 增量推送，`photos.ts` HEIC 转 JPEG，`index.ts` 接 hooks / git / 窗口）、`src/renderer/remote/`（会话列表、执行发消息 / Esc / 新建会话）、`src/shared/remote.ts`、`src/shared/transcript-chat.ts`、设置 · 手机（`PhonePane.tsx`，Figma 45K）；hooks 有手机连着时挂起权限请求、AskUserQuestion 用 `updatedInput.answers` 作答；守护进程 PermissionRequest 转发等 125 s；新依赖 `ws`、`uqr`（都是 MIT）。测试：`remote.test.ts`、`transcript-chat.test.ts`、`crypto.test.ts`、`server.test.ts`、`feed.test.ts`、`photos.test.ts`、`bridge.test.ts` 新增 3 条、`model.test.ts`、`phone-model.test.ts`；e2e `remote.spec.ts`（假手机配对 → 会话列表 → 发文字和照片进假 Claude → 挂起的权限从手机允许 → 读 transcript 并收到追加 → 撤销后断开，设置 · 手机 两种主题截图 `test-results/remote/`）
  - [x] 手机端的 Git 出口（2026-11-01，PRD v1.115）：合并到 main 并推送 / 创建 PR / 推送到 PR #N / 打开 PR #N、归档，走窗口里 Git · 变更 的同一段代码（先抽出 `exitPlan` / `shipContextFor`），进度随会话列表推给手机（45I 底部按钮、45J 进度面板）；e2e `remote-exits.spec.ts`（假手机问出口 → 合并到 main → agent 写说明 → 手机改说明后执行 → main 上是改过的说明 → 归档）
  - [ ] 「合并 PR #N…」的合并面板放到手机上
  - [ ] 设置 · 手机 的「推送」开关（和 P4 一起）
- [x] S1 手机端改成原生 SwiftUI（2026-11-01，PRD v1.119）：`ios/`（XcodeGen、iOS 26、Swift 6），功能同原 Expo 版（扫码 / 输码配对、会话列表、聊天、工具详情、权限和提问、照片、新建会话、Git · 变更和出口、归档），系统玻璃；`mobile/` 删除。测试：`ios/WaviTests` 19 项（加密对 `remote-vectors.json` 逐字节、Format、配对链接）、Mac 端 `vectors.test.ts`、`phone-assets.test.ts`、`feed.test.ts` 新增 1 项。iOS 26.3 模拟器对替身 Mac 走过每一屏；iPhone 17（iOS 27.0.1）Release 装机，局域网和 Tailscale（蜂窝）都连上、发消息和回复都能看到
- [ ] P3 手机端的其余项（PRD v1.114）
  - [x] 应用（2026-11-01）：扫码 / 输入配对码（PAKE，Mac 端 `pakeReply`）、会话列表、聊天视图（Markdown、思考、工具行和 MiniDiff、当前动作）、工具详情 diff、权限和提问面板、照片（拍照 / 相册，手机上重编 JPEG 去掉位置）、中断、新建会话（项目 / worktree / 基于 / 分支名 / 智能体 / 首条消息）、Git · 变更和文件 diff，深浅两种主题；Keychain 存设备密钥，断线自动重连；Mac 不认识这台手机时保留配对、提示并慢慢重试。测试：`mobile/` 的 `crypto.test.ts`（和 Mac 的加密逐项互通）、`client.test.ts`（对真实 `RemoteServer` 配对、请求、重连、撤销）、`model.test.ts`；Mac 端 `server.test.ts` 新增 PAKE 计次。iOS 模拟器里对替身 Mac 走过以上每一屏
  - [ ] TestFlight：团队 `U9XR52C9HW`、Bundle ID `app.wavi.remote`；`cd ios && xcodegen` 后用 Xcode Archive 上传（要在 App Store Connect 建 App，ATS 例外要写理由）
  - [x] 真机经 Tailscale 和局域网连接、ATS 和本地网络权限（2026-11-01，PRD §6.16）
  - [x] 45I 的出口按钮和 45J 进度面板（2026-11-01，随 Git 出口）
  - [x] 液态玻璃（2026-11-01，PRD v1.117，Figma 46′）：`mobile/src/ui/atoms.tsx` 的 `Glass`（iOS 26 `GlassView`，更早退回实色）和 `ScrollEdge`，标题栏、输入框、Git · 变更 的出口浮在内容上，面板和附件菜单是着色更重的玻璃。iOS 26.3 模拟器里对替身 Mac 深浅两种主题看过会话列表、会话页、附件菜单、出口面板、Git · 变更；iOS 26 以下的退回样式没在模拟器里看过
  - [x] 46″ 细节（2026-11-01，PRD v1.118）：「总是允许」改成整宽按钮，面板底角 54 和屏幕圆角同心；模拟器里浅色看过权限面板
  - [ ] 45G 的「文件」
- [ ] 手机端生产级设计（2026-11-07 定，PRD v1.141）：Figma「手机 · iOS」页
  - [x] 第 0 轮（2026-11-07，作者已确认）：第 59 节 `888:43993`，OpenAI Style 的 variables、17 个文字样式、22 个组件，深浅两版总览；会话列表标题定为 60C（第 60 节 `899:2079`）；被取代的旧稿已删
  - [x] 第 1 轮出稿（2026-11-07）：第 61 节 `906:1776`，会话列表、会话页、权限、提问、Git · 变更、新建会话，深浅各一套；作者已看过并要求开始第 2 轮
  - [x] 第 2 轮（2026-11-07，作者已确认）：第 62 节 `913:2662`，连接状态 4 屏、会话页升级、断线时的会话页（深浅），Live Activity 汇总行和已过期 3 张
  - [x] 第 3 轮（2026-11-07，作者已确认）：第 63 节 `919:3843`，36 屏状态矩阵（配对 6、会话列表 3、会话页 8、权限和提问 5、Git 和出口 6、新建会话 5、无障碍 3），深浅各一
  - [x] 按第 59–63 节改 `ios/`（2026-11-07，PRD v1.143）：token、Dynamic Type、降低透明度、减弱动态效果；全部画面和状态；连接失败原因（手机判断，`hello` 加协议号）；工具调用合成一句、这一轮的改动、回执；Live Activity 汇总行和已过期。测试 `WaviTests` 38 个（`TranscriptGroupsTests`、`FormatTests`、`LinkTests`、`ActivityStateTests`）、`server.test.ts`、`phone-assets.test.ts`；iOS 26.3 模拟器对替身 Mac 截了深色、浅色全部改过的画面，字号特大（AX XL）截了主画面，降低透明度只截了深色。真机没试：Tailscale 下的失败原因、锁屏「已过期」（要 10 分钟不更新）
  - [x] 第 64 节和实现（2026-11-07，PRD v1.144）：两边头像、Markdown 表格、头像在手机上选、输入框按钮居中、会话设置（GUI 会话全部 agent；终端里的 Claude）。测试 `session-settings.test.ts`、`terminal-settings.test.ts`、`claude-terminal.test.ts`、`normalize.test.ts`、`remote.test.ts`、`model.test.ts`、WaviTests `MarkdownTests`；Claude 终端的按键用真 TUI 在隔离目录里跑过；iOS 模拟器对替身 Mac 截了深色、浅色、字号特大。真机没试
  - [x] 手机新建的会话一律是 GUI 会话、手机打开的会话算看过（2026-11-08，PRD v1.161）：建好就能改模型、思考程度、模式。测试 `e2e/remote-gui.spec.ts`
  - [x] Mac 端：手机按 agent 拿模型清单、新建时带上选中的模型（2026-11-08，PRD v1.161 ③）。测试 `remote.test.ts`、`remote/model.test.ts`、`e2e/remote-gui.spec.ts`
  - [x] 手机端：新建会话「智能体」下面的「模型」行和菜单、会话设置「权限」改名「模式」（Figma 第 67 节）；只能建终端会话的 agent 不显示这一行，GUI agent 列不出模型或 Mac 没读到时只有「默认」。会话里改的模型和思考程度不会成为这家下次新建的默认值（只有新建表单里选的会）
  - [ ] 终端里的 Codex 会话设置（读 rollout 的 `thread_settings_applied` 拿当前值和模型清单）
  - [ ] Figma 里删掉被取代的 45A、45D、46′G、46′C（等作者确认）
  - [ ] 离线时显示上次的对话（现在离线进会话是空的）；重连的退避让 Mac 恢复后要等几秒才连上
- [x] S2 灵动岛和锁屏卡片（2026-11-01，PRD v1.122，Figma 47）：WidgetKit 扩展 `ios/WaviActivity`，App 前台和刚退后台时更新，按钮走 `LiveActivityIntent`（允许 / 拒绝 / 提问选项，「更多」进 App）。测试 `ActivityStateTests`；iOS 26.3 模拟器对替身 Mac 点过提问选项和锁屏上的「允许」。作者手机上没试
- [x] 手机提问修复（2026-11-01，PRD v1.123）：接管旧守护进程时不为手机挂起（它 10 s 就答空，回答会白发）；窗口重新接上同一进程时保留待回答的提问和权限。测试 `bridge.test.ts`、`daemon-endpoint.test.ts`，`e2e/remote.spec.ts` 新增 AskUserQuestion 端到端
- [x] S2 空闲态（2026-11-01，PRD v1.124，Figma 47′）：没有要显示的会话时不立刻结束，换成「空闲」，安静 30 分钟后结束；只接着已有的卡片。测试 `ActivityStateTests`；模拟器对替身 Mac 看过紧凑和展开态，锁屏没截图。App 挂起时到点结束要等 S4
- [ ] S3 蓝牙后台更新：先实测后台被蓝牙唤醒时能否更新灵动岛；Mac 端 `@stoprocent/bleno`（不在 v2）
- ~~S4 APNs：Mac 直发，.p8 存 Mac 钥匙串~~（v1.220 改为经推送转发服务，见下面 v2 阶段 2）

### F22 v2「放进口袋也能管」（2026-11-19 定，PRD v1.220）

每个阶段先出 Figma 稿给作者看，再交给 Pi 实现。
- [ ] 阶段 1 · GUI 会话的权限、提问、计划确认在手机上答（v1.220 ①，PRD F22 验收 ⑨）
  - [x] Mac 端：`GuiPrompt` 进手机的 prompts（`answerable`），手机的回答转成 `GuiAnswer` 走桌面卡片同一段代码，先答的生效；Claude、Codex、ACP 三类驱动
    - [x] 权限和提问（2026-11-19）：GUI 会话的 `GuiPrompt` 以 `answerable: true` 进手机的 prompts 和 `prompts` 事件（不经 hook 挂起，同一会话的 hook 提示不再推给手机），手机按钮按 kind 选 option（`allow_once` / `allow_always` / `reject_once`）或按问题文本作答，走 `host.answer` 同桌面卡片一段代码；手机先答时 Mac 的卡片、Mac 先答时手机的面板都在 1 s 内收起（e2e `remote-gui.spec.ts` 各一条，Claude / Codex / ACP 三类假驱动都跑过）。`GuiHostDeps.prompts`、`src/main/gui/index.ts` 的 `setGuiPrompts` / `answerGuiPrompt` / `isGuiSession`、`src/main/remote/gui-prompts.ts`；手机上拒绝可以带理由（`PhoneCommand permission` 新加可选 `message`）
    - [x] 计划确认（2026-11-19）：手机能收到 `kind: 'plan'` 的 prompt（`RemotePrompt` 新的计划变体，带 plan 的 Markdown 和 `answerable`），新命令 `plan`（`keep-planning` / `approve-ask` / `approve-auto`，继续规划可以带理由）走 `answerGuiPrompt` → `GuiAnswer`，桌面计划卡片同一段代码；e2e 里批准并自动接受编辑后 agent 继续、Mac 的计划卡片 1 s 内收起、模式变成接受编辑，继续规划后仍在计划模式（假 Claude）。Swift 只加了线格式（`RemotePrompt.plan`、`PhoneCommand.plan` 和它的样例）；手机面板仍是 Figma 100，面板做好之前手机把 `kind == "plan"` 从 prompt 列表里滤掉（`AppModel.promptsListed`），计划在 Mac 的卡片上答
  - [x] Figma：手机的计划确认面板（2026-11-19 作者确认 100A `1754:8618` 深 / `1754:8800` 浅、100B 长计划 `1754:8709` 深 / `1754:8891` 浅）
  - [x] 手机端（2026-11-19）：计划确认面板，和权限、提问面板同一套部件（`Head` 写「等你确认计划」和已等时间，标题 + 计划正文在最多 60% 屏高的滚动区里，按钮钉在下面），正文和桌面计划卡片一样拆（`planParts`），标题只写计划自己的名字（100A 的「会话过期自动续期」），因为上面一行已经写着「等你确认计划」；没有名字时写「计划」，「计划：<名字>」这种写法只留在没有 Head 的回执行；正文走 `MarkdownText`；三个整宽按钮从上到下「批准并自动接受编辑」（主）/「批准，编辑时问我」/「继续规划」，英文同桌面卡片，文字都在 String Catalog；发不出去时同一句 `Notice`，不能回答时同一句「知道了」。`AppModel.promptsListed` 不再滤掉计划；Live Activity 还是没有计划的样子（在 `activityState` 里滤掉，注释指向 100），回执和提问一样写「在这台手机上回答 · 计划：<名字>」（`receiptNaming`）。测试 `FormatTests`（`planParts`、回执的名字）、`ActivityStateTests`（计划不出卡片）、`PlanSheetShots`（模拟器里截图）；权限、提问面板复用 `PromptSheet` 不变
- [x] 阶段 1 · 离线和重连（v1.220 ④，验收 ⑫）
  - [x] Figma：沿用已确认的 62B（会话列表「显示的是 N 分钟前的状态 · 重试」）/ 62F（会话页断线）/ 63B3（还没有缓存），不新画
  - [x] 手机端（2026-11-19）：`ios/Wavi/Store/Cache.swift` 把会话列表（带 Mac 发来的时刻）和每个会话最近 200 条对话写成 `Application Support/Wavi/Remote/<配对密钥摘要>/` 下的 JSON（首解锁后可读、不进备份、写时合并 1 s 防抖、不在主线程）；冷启动连不上时 `AppModel` 先读它，列表走 62B、会话页走 62F、没缓存时是 63B3，连上后照旧用 Mac 的快照和 feed 替换；重连换成 `RemoteClient` 里的 `Reconnect`（前台 1 秒、之后每 2 秒，连上并站住后从 1 开始，Mac 不认识这台手机、协议对不上或连开连断三次时 30 秒），网络变化和回到前台仍立即重连。测试 `WaviTests/CacheTests.swift`（来回、200 条上限、按配对分开、取消配对后清掉、列表里没有的会话被剪掉、重连的等待与重置、有缓存和没缓存的冷启动）；截图 `test-results/offline/offline-{list,session}-{dark,light}.png`（`WaviTests/OfflineShots.swift`）。没做：真机验证 ⑫（Mac 退出后打开 App），模拟器里没有替身 Mac
- [ ] 阶段 2 · 推送（v1.220 ②③，验收 ⑩⑪）
  - [ ] 作者：Apple Developer 里建 APNs 密钥（.p8），放进转发服务的 Vercel 环境变量
  - [ ] 转发服务：无状态 HTTPS 函数、独立的 Vercel 项目，签 JWT 转给 APNs，按 device token 限速，不记录内容
  - [ ] Mac 端：等你处理 / 做完 / 出错时加密后交给转发服务，手机在前台连着时不发；设置 · 手机 每台设备的「推送」开关
  - [ ] 手机端：通知权限、device token 和 Live Activity push token 交给 Mac；Notification Service Extension 解密；权限通知的「允许 / 拒绝」；Live Activity 后台 start / update / end
  - [ ] Figma：通知的文字和按钮、设置 · 手机 的「推送」开关
- [ ] 阶段 2 · TestFlight 外部测试（验收 ⑬；作者在 App Store Connect 建 App）
- [ ] 手机看板（2026-11-22 定，PRD v1.229，Figma 103 `1853:9213`）
  - [x] Figma：103A–103I 深浅各一，进度以 103′ `1860:10582` 为准（卡片按状态上色，横屏卡片固定三行），作者 2026-11-22 确认
  - [x] Mac 端和线格式（2026-11-22）：`RemoteSession` 的 `checks` / `stat` / `github`，`github-board` / `github-detail` / `github-start`，`new-session` 的 `task`；Swift 只加线格式。`src/shared/remote.ts`、`src/shared/github-board.ts`（新增 `startBranch` / `BoardStart`）、`src/main/remote/index.ts`、`src/main/remote/github-start.ts`、`src/renderer/remote/*`、`src/renderer/new-session/hand-task.ts`、`src/shared/remote-wire-samples.json`、`ios/Wavi/Model/Wire.swift`、`ios/WaviTests/WireTests.swift`；e2e `remote-github.spec.ts`。手机界面还没做
  - [x] 手机端：标签栏、进度（竖屏分段、横屏五列）、GitHub 列表 / 详情 / 交给 agent、gh 没登录和离线（2026-11-22）：`ios/Wavi/App/WaviApp.swift`（标签栏、两个栈、记住的页签）、`App/Orientation.swift`（只有进度能横屏）、`Model/Board.swift`（分组和卡片色、检查行、横屏第三行、GitHub 列表和详情、旧 Mac）、`Views/BoardView.swift`、`Views/GitHubItemView.swift`、`Views/NewSessionView.swift`（任务模式）、`Views/Theme.swift`（`card-*`、卡片圆角）、`Model/AppModel.swift`（每次请求的超时）、`project.yml`（横屏）；`src/main/remote/phone-assets.test.ts` 加 15 个 `card-*` 颜色和 7 个图标，重生成 `ios/Wavi/Resources/Shared.json` 和 `ios/Wavi/Assets.xcassets/Icons`。单测 `WaviTests/BoardTests.swift`（分组顺序、颜色、横屏第三行、旧 Mac、GitHub 列表和详情），截图 `WaviTests/BoardShots.swift` → `test-results/board/`（进度竖排 / 横排、GitHub 列表、issue / PR 详情、交给 agent、gh 没登录、离线，深浅各一）。真机上还没看过
- [ ] 下一版（v1.220 ⑥）：会话行的 todo / workflow / 派活子会话 / context 占用；输入框「/」菜单、复制消息；手机上的提交 / 同步 / 拉取、「合并 PR #N…」面板、CI 状态

## 进行中：会话头 git 按钮（2026-11-30 定，PRD v1.257）

- [x] 调研：Paseo / T3 Code / Orca 源码，GitHub Desktop、VS Code、Zed、Conductor、Claude Code 桌面版、Codex app、Cursor、Superset 的做法（结论在 PRD v1.257 变更记录）
- [x] 设计：Figma 120（第一稿）、120′（去掉分割线、B9 写「让 <agent> 解决冲突」，作者选写法 ①）
- [x] 主按钮和菜单的纯函数（B1–B12、菜单各项的置灰原因），`src/shared/git-button.ts`，取代原来 `ship-chain.ts` 的规则 a–g；单测
- [x] 会话头按钮、⌄ 菜单、悬停提示、结果提示（`src/renderer/session-header/`），两种主题
- [x] 每步只做一件事：推送不先拉取、不变基；拉取 <base> 单独一步；推送基线后不盯 CI；合并 PR 不弹面板；创建 PR 直接建
- [x] 提交和创建 PR 的文字改由 headless 小模型写（去掉「会话里的 agent」写 commit.md / pr.md 和「扫一眼」），提交后可撤销
- [x] 去掉 Git · 变更 的出口区、Ship 块和存盘的运行（`saved-runs` 的 ship 部分）；⇧⌘M、⌘K Git 组、F26「批准」、自动归档改接新函数
- [ ] 手机：这一版界面不改，出口文字从新函数读；手机的按钮和菜单另开一轮 Figma
- [x] e2e：会话头按钮的提交 → 推送（被拒 → 拉取）→ 创建 PR、本地合并 → 推送 <base> → 归档、冲突交给 agent；两种主题截图
- [x] 创建 PR 的撤销：建之前取消、建之后关闭 PR（PRD v1.272，Figma 120″）

## 进行中：任务看板（2026-11-25 定，PRD v1.249）

- [x] 设计：Figma 第 114 / 115 节，定稿 115A4；PRD v1.246
- [x] 共享契约：`src/shared/task-board.ts`（类型、`taskState`、树、校验、文件解析）、`TrApi.tasks`、preload
- [x] main：`src/main/tasks/`（唯一的写者，JSON 存储，`registerTaskHandlers`，单测）
- [x] `wavi task add | update | ls | show`、`wavi run --task`、`wavi --skill` 的「A card from the board」、卡片送给 leader（`src/shared/dispatch.ts`、`src/renderer/dispatch/task-commands.ts`、`task-deliver.ts`）；单测
- [x] 画布和页签：`src/renderer/tasks/`（平移缩放、便利贴、曲线、点阵加微光（带过渡）、动态、工具条、缩放），`overview/` 加第三个页签；深浅色 100% / 50% 截图对过 115A4 / 115A4′ / 115A4b
- [x] 卡片的「停止」「取消任务」「删除」（详情浮层，`src/renderer/tasks/Detail.tsx`）；项目标签的「设置…」接到已有的「新建 leader…」（设置里「leader 会话」关着时打开 设置 · 自动化）
- ~~卡片「交给主理人」：待派发的根卡在 leader 设好之后手动送出~~（v1.250 改为每张根卡贴上时自己选主理人、新开会话，不再送给项目 leader）
- [x] v1.250（Figma Screens 2 第 116 节）：去掉项目标签；便利贴自由拖动（`Task.pos`，子树跟着走，重启还在）；新建框多行输入 + 主理人菜单（Claude Code / Codex / 暂不派发），贴上时新开会话绑定根卡并送去卡片消息（`src/renderer/dispatch/task-deliver.ts` 的 `startCardLeader`，不再送给项目 leader）；动效（贴上、派发、连线、拖动、状态变化、删除，减少动态效果时只淡入淡出；`motion.ts`、`dot-field.ts` 的涟漪）。主理人没能起来时（不是 git 仓库、项目没了、建不出 worktree、会话没加上、没绑到卡上）在「动态」写一行「#号 没有派发：原因」，卡停在待派发；记着的 agent 现在不可用时新建框回到「暂不派发」（不改记着的选择）。未做：贴上时新建框朝新卡的位置缩小（只原地缩小淡出，新卡的位置在贴上那一刻还不知道）
- [ ] 主理人菜单（Figma 114C：换 agent 和模型、「打开主理人会话」、「不再由它派发」、派发依据一行）；详情浮层的「最近活动」多行和「派发依据」
- [x] e2e：`e2e/tasks-board.spec.ts`（16 条，真实 handler：含拖动、新建框、动效）、`e2e/tasks-dispatch.spec.ts`（5 条：贴卡带 agent 新开会话并只送一次、暂不派发不开会话、`wavi task add`、`wavi run --task` 绑定、`--done` / `--note`）；点阵帧率：执行者实测 e2e 构建下约 60 fps（约 9,968 个点，100%，持续移动鼠标），我没有复测
- [x] v1.251：主理人会话把卡片当启动命令里的第一条消息（`setLaunch`，同 `wavi run`），贴上即开工；之前在真实 Claude 上卡片被挂在终端下等「送进去」
- [x] v1.275（Figma 127）：新建框复用 GUI 输入框，卡片带附件，agent · 模型合成一个菜单（见「当前位置」2026-12-04）
- 已验证（2026-11-25，v1.250 分支）：`npm run check` 通过；两个任务 e2e 共 23 条通过（假 `claude`，只验证了 Claude Code 的主理人会话；e2e 里 Codex 没装，菜单里是灰的「没装」）。未验证：真实 Wavi 里让真 agent 走一遍整条链（贴卡 → 主理人拆分 → `wavi run --task`）；Codex 当主理人；动效的观感只看了截图、没有录屏对过；触控板双指平移和捏合缩放（只测了 ⌘ 滚轮）；点阵在真机上的帧率

## 进行中：F27 用户级指令文件（2026-12-05 定）

PRD F27 / v1.279，Figma 128（`2196:7612`）。

- [x] Figma 128A / 128A′ / 128B（作者 2026-12-05 确认）
- [x] 路径表和合并规则（`src/shared/`），主进程的读、写、监视 IPC
- [x] 设置 · 指令页：列表、编辑区、自动写盘、保存失败
- [x] 单测和 e2e

## 进行中：F26 自动领取 GitHub issue（2026-11-20 定）

PRD F26 / v1.242。

- [x] Figma（102，Section `1824:80380`，102A–D、102A′ / 102B1′ 浅色，作者 2026-11-20 确认）：设置 · 自动化「GitHub issue」一段（项目开关、领取范围、label、智能体 / 模型 / 权限、验收命令、间隔和上限）、Git · 变更 的报告块和「批准」、看板 · GitHub 行状态、会话头「自动领取 #号」、通知；两种主题
- [x] `src/shared/issue-watch.ts`：领取资格（两档、label 由谁打）、状态机、排队和每天上限、报告文字、`Closes #号`
- [x] `src/main/issue-watch/`：轮询、写权限缓存、领取（指派 + 👀）、`issue-watch.json`、验收命令（和 F24 前置检查共用 shell 调用）、批准后的合并 → 审阅 → 推送
- [x] `src/renderer/issue-watch/`：开会话、等一轮结束、发回失败输出；报告块；设置一段
- [x] e2e（假 gh、本地 bare 远程）全链路：`e2e/issue-watch.spec.ts`
- [ ] `meloer101/wavi-pr-loop-test` 上真实走一遍（要作者的 gh 账号：被指派、加 👀、推送后 issue 被关闭）

## 进行中：F25 Ultracode（2026-11-11 定）

PRD F25 / §6.20，Figma 74（`1177:54922`）。
- [x] 共享模型：三种来源（stream-json 行、结束快照、journal）读成同一个 run（`src/shared/workflow-run.ts`）
- [x] 终端会话：hook 后读 run 的 journal 和结束快照（`src/main/hooks/workflows.ts`），workflow 里的 agent 不再算 subagent
- [x] 会话状态：Stop 的 `background_tasks` 里还有 workflow 时保持运行中，run 结束后变已完成
- [x] GUI：Ultracode 开关（只在 `ultracodeAvailable` 时出现，不记住）、Workflow 确认画在运行卡上、运行卡、停止（`stop_task`）
- [x] 侧栏：workflow 行和 phase 行，点了收起；终端 Claude 会话头的 Ultracode
- [x] e2e `gui-workflow.spec.ts`（假 Claude：开关、确认、运行、侧栏、停止，两种主题截图）
- [ ] 真 CLI 实测一次（要花额度，待作者同意）：Wavi 启动的会话里 workflow agent 的 hook 是否带 `agent_id`、`background_tasks` 实际值、`-p` 下 `task_*` 的节奏、各权限模式下 Workflow 是否自动放行
- [ ] 其余 agent 的同类模式（Copilot `--fleet`、Droid missions、Kimi `/swarm`、Grok workflow、Antigravity `/boost`、CodeBuddy teams、Cline `/team`），14 家本机没装
- [ ] 手机端显示 workflow

## 已完成

### M0 · 工程地基与技术预研（2026-10-13）
- [x] electron-vite 脚手架、MIT 许可证、README、CI（typecheck · lint · Vitest · Playwright）
- [x] Figma 变量导出为 `tokens.css`（深色 + 浅色），应用外壳
- [x] 预研：发送协议、Codex 粘贴突发、`--settings` 合并（结论见 PRD §6.6、§6.9）

### M1 · 终端 + 输入栏（2026-10-13）
- [x] PtyHost、多会话、`TerminalSurface`、xterm 配置、键位映射
- [x] 输入栏和发送协议，Claude 发送矩阵 8 / 8 通过（输入栏后来在 v1.2 取消）
- [x] 手动添加项目和会话、按会话启动 agent、启动弹窗保护

### M2 · 状态与即时回复（Claude）→ MVP（2026-10-14）
- [x] 按次注入的 hooks、HookServer、状态机与自愈；侧栏、系统通知、Dock 角标
- [x] 权限确认、AskUserQuestion 点选与数字键作答（v1.2 改为只做状态）；⌘K 基础版
- [x] 会话标题默认取首条 prompt

### M3 · 外观设置 + Codex 适配 → v0.1.0（2026-10-14）
- [x] 设置 · 外观：中英文字体分别设置、字号、行高、连字、侧栏毛玻璃、浅色 / 深色、实时预览
- [x] Codex：按次注入 hooks、固定信任、权限确认、标题判断状态、空闲时 Ctrl+C 保护
- [x] 打包（arm64 / x64 的 dmg + zip）、图标、新版本提示、发布流水线（ad-hoc 签名，未公证）

### 2a · 可靠性 → v0.1.1（2026-10-15）
- [x] A1 关窗口只隐藏；⌘Q、⌘W、移除项目前确认；正式版去掉 Reload / DevTools
- [x] A2 重启后首次打开会话用 `--resume` 接上原对话
- [x] A3 agent 不在运行时不把文字当命令发给 shell
- [x] A4 `/clear`、`/resume` 后状态不再卡在“已退出”
- [x] A5 终端进程崩溃后自动重启，可一键全部恢复
- [x] A6 启动中、被信任弹窗挡住时如实显示
- [x] A7 中断后几秒内回到空闲
- [x] A8 找不到命令、目录不存在、hooks 不可用时明确提示
- [x] A9 hook socket 移到 userData 并自愈
- [x] A10 设置写入失败后仍能继续保存
- [x] A11 关闭运行中的会话、移除项目前确认
- [x] A12 工作区、草稿、窗口位置改由主进程原子存储，自动迁移

### 2b · 日常体验 + 总览 → v0.2.0（并入 v0.3.0 发布，2026-10-19）
完成标准：Figma 09 / 11 还原；下面的未完成项全部关闭。
- [x] 改名 Wavi（appId、`TERM_PROGRAM`、旧配置自动迁移；`npm run dev` 用独立配置）；`npm run app:install` 链接版安装，构建后自动刷新 / 提示重启（2026-10-18，PRD v1.11）
- [x] B10 没有会话时主区给出下一步（打开项目、拖入文件夹；2026-10-17 由 B20 欢迎页取代）
- [x] B11 未完成的入口先隐藏；会话标题栏 “…” 菜单（重命名、在 Finder 中显示、复制路径、关闭会话）
- [x] B13 主区最小宽度 560，放不下时右侧面板浮层显示并带关闭按钮
- [x] B1 会话可以重命名（双击标题或 “…” 菜单）；标题移出窗口拖拽区，真实双击才到得了页面（2026-10-18）
- [x] 会话标题用 agent 自己起的名字（Claude `ai-title` / Codex `thread_name`，Wavi 只读不生成）；Wavi 重命名过的不再被替换；旧版存下来的首条 prompt 标题在恢复会话时升级（2026-10-18，PRD v1.14）
- [x] PRD §3.3 侧栏层级：项目 › 会话，项目可折叠；取消置顶队列（替代 B3）
- [x] F9 状态总览 v2（2026-10-17）：列表原地展开终端、看板状态色块卡片、会话浮层；列表去掉分隔线、隐藏空分组（2026-10-18，PRD v1.15）；看板浮层放大，并支持并排最多 4 个会话、拖动换位置和调整大小、拖边缘调整整个浮层（2026-10-20，PRD v1.39–v1.42）
- [x] PRD v1.2 “终端就是全部界面”：去掉输入栏、PromptBar 和生命周期卡片；终端行高 1；终端底色跟随主题
- [x] PTY 守护进程（从 M6 提前，2026-10-16）：⌘Q 后 agent 继续运行，重启接回同一进程；关闭期间的 hook 事件会补放；“退出并结束所有会话” ⌥⌘Q

- [x] B2 侧栏第二行：一轮结束后显示最后一句回复（Stop hook 的 `last_assistant_message`，重启后保留），时间列显示“3m 前”
- [x] B4 “已完成 · 未读”在侧栏补上文字和最后一句回复，不只靠颜色
- [x] B5 / F10 侧栏和总览时间按状态切换：运行中为本轮用时，等你处理为“已等 3m”（从开始等待算起，超过 5 分钟加粗），其余为“5m 前”
- [x] B6 / F10 通知写“项目 · 会话”和问题或最后一句回复；1 s 内完成的多个会话合并成一条，点击打开总览
- [x] B7 新建、打开或再次选中会话后焦点自动进终端（包括 ⌘K 选中、⌘O 打开已有项目、恢复后首次启动）
- [x] B8 快捷键和菜单：⌘\ 侧栏、⌘⌥B 右侧栏、⌘F、⌘+ / ⌘- / ⌘0；“文件 / 编辑 / 会话 / 显示 / 窗口”菜单全部中文；快捷键显示在菜单、⌘K 和侧栏
- [x] 侧栏快捷键改为 ⌘B（左侧栏）/ ⇧⌘B（右侧栏），同 VS Code（2026-10-18，PRD v1.20）
- [x] B9 侧栏收起时标题栏提示“N 个会话需要你”（计数同 Dock 角标，点击打开总览）
- [x] B15 设置：英文字体只列实测等宽的字体（名字只在无法测量时兜底）；中文字体按简体 / 繁体 / 日文 / 韩文 / 其他分组，可搜索；“恢复默认”重置除主题外的外观设置
- [x] B16 用语统一为“打开项目”“终端”“新建 Claude Code 会话”；⌘K 会话顺序与侧栏一致，侧栏可见的前 9 个显示 ⌘1–⌘9
- [x] B17 主题自己变成深色：dev 与正式版共用 settings.json 但 localStorage 分开，旧的 `tr.theme.v1` 每次启动都会被迁移进设置——迁移已删除；主题色块上的方向键只移动焦点（Space / Enter 才选中）；⌘K 的 ↑ 不再从第一项绕到列表末尾的主题操作
- [x] B18 终端内搜索 ⌘F（计数、区分大小写、↵ / ⇧↵）、设置 · 辅助功能 · 读屏模式、WebGL 丢失后下次显示时重试（连续丢失 3 次才固定用 DOM 渲染）
- [x] B19 终端选区 ⌘C / ⌘V：⌘A 全选、拷贝（含中文）、无选区时不改剪贴板也不发 ^C、粘贴、bracketed paste 包裹均有 e2e；agent TUI 开启鼠标上报时可按住 ⌥ 拖动选中（之前完全无法选中）
- [x] 出错的会话给出下一步：终端下方的条带写出错误；“让 agent 修复”（进程已退出时先 `--resume` 接上，再按发送协议把错误发给 agent）；“重试这一轮”（发“继续”）或“重新启动”；启动类问题（找不到命令、目录不存在）只说明原因
- [x] “等你处理”改用品红（2026-10-18，PRD v1.24）：Figma 变量和 `tokens.css` 一起换，总览看板的 `card/attention*` 同步；琥珀只留给图谱第 4 条 lane 和终端黄色
- [x] 侧栏与主区之间的分隔线换成主区左侧圆角 16（2026-10-20，PRD v1.43）
- [x] 右侧栏改为浮在主界面底板上，开毛玻璃时四周留白不再变色（2026-10-20，PRD v1.45）
- [x] 侧栏可拖右边缘调宽（200–480，保存，双击恢复 264），主区取剩余宽度（2026-10-20，PRD v1.44）
- [x] B20 / F18 欢迎页重做（Figma 14）：问候 + 一句话 + 一个下一步，有项目时换成快捷键提示；Claude Code 和 Codex 都没装时出现 agent 选择和安装命令；去掉最近项目和“已安装”列表；侧栏空状态只留一行
- [x] B21 主目录作为会话文件夹时反复弹“Wavi 想访问桌面”（2026-10-26，PRD v1.72，v0.8.1）：文件视图对根目录的递归监视、非 git 文件夹的遍历和终端路径的解析，在根目录是主目录（或包含桌面、文稿、下载）时跳过这三个文件夹，只监视主目录自己的条目。`src/main/protected-folders.ts`，测试 `protected-folders.test.ts`、`worktree-files.test.ts`。没处理：主目录本身是 git 仓库时 git 仍会读这三个文件夹；那台电脑上的实际触发条件没有复现过，是按代码推断的
- [x] B22 项目主目录检出功能分支时「合并到 main…」「创建 PR」是灰的（2026-10-27，PRD v1.77）：只在主目录检出基线分支本身、没有基线或分离 HEAD 时禁用（`onOwnBase`），Worktree 详情里主目录也有「合并到…」
- [x] B23 输入法拼音写到终端右边缘时卡片被推向左边、上屏后回不来（2026-10-28，PRD v1.88）：预编辑文字和 xterm 的输入框不超出终端屏幕（`placePreedit`，`src/renderer/terminal/ime.ts`），e2e `cjk-input.spec.ts` 复现并覆盖
- [x] B24 接了鼠标的 Mac（系统设置「显示滚动条：始终」）上每个终端右边多一条滚动条颜色的竖带（2026-10-30）：xterm 6 自己画滚动条，但它的 `.xterm-viewport` 仍是 `overflow-y: scroll` 且铺满整个终端，原生轨道（10px）贴在终端右边缘。全局去掉这个原生滚动条（`src/renderer/styles/base.css`），设置预览里同样的规则合并进来。用 `::-webkit-scrollbar` 强制常驻滚动条实测：修复前 viewport 占 10px、右边缘是轨道色，修复后 0px、和终端底色一致，滚轮翻 scrollback 不受影响
- [x] B25 squash 合并到 main 之后底部仍出「合并到 main 并推送」，再点会让 agent 重写提交说明、往 main 写空提交（2026-10-30，PRD v1.101）：按提交数分支仍领先；改为按内容判断（合进基线后的树等于基线的树），出口预检和合并预检都用它
- [x] B26 Git · 图谱一个提交上有多个 ref 胶囊、右侧栏变窄时，每个胶囊都缩成只剩边框和半个图标，提交说明也被挤没（2026-10-30）：胶囊各自 `flex-shrink`、提交说明 `flex-basis: 0`。胶囊合进最多占半行的 `.pills`，放不下的换到被裁掉的第二行、整个隐藏；`Pills`（`GraphView.tsx`）在宽度变化时把组宽收到第一行最后一个胶囊（向上取整，否则小数宽度会把它也挤下去）
- [ ] B27 「合并到 main 并推送」写死 squash，squash 后分支不是基线的祖先、提交图和「领先 N」把它当成没合并（2026-10-30，PRD v1.105）：方式跟随仓库（GitHub 设置或第一次选后记住），squash 后分支移到 squash 提交上。主进程、共享层和出口 A 取用仓库的方式（`exitMethod`：仓库的默认方式，不允许时取第一个允许的，没有 GitHub 设置时 squash；步骤标签写方式；2026-11-10，PRD v1.170）已完成；「合并方式」一行、第一次选并记住方式的界面等 Figma 第 43 节定稿
- ~~B12 选项条文案和焦点~~：PromptBar 已在 v1.2 取消
- ~~B14 浅色主题配渐变背景时文字看不清~~：渐变 / 图片背景已取消

### M4 · Worktree 全链路 + Diff 审阅 → v0.3.0（2026-10-19）
完成标准：Figma 03 / 05 / 15 还原；L1 / L4 / L5 完整跑通；git 操作有基于临时仓库的集成测试。
- [x] F4 新建会话面板 ⌘N（2026-10-18，Figma 15，PRD v1.12 / v1.13）：项目 · 工作目录（新 worktree / 当前目录，按项目记在 workspace.json）· 基于（可搜索，本地 / 远程两组，已在其他 worktree 里的分支改为在那里开）· 智能体 · 高级（分支名 `<前缀>/<两个词>` · 文件夹 · 准备）；不写任务、不送首条 prompt；非 git 文件夹和分支名重复的提示；⌘N、项目标题 ＋、空项目的“新建会话”、Worktree 视图 ＋、⌘K “新建会话…”都打开面板，会话右键“在此新建会话”直接开；e2e `new-session.spec.ts`（15A–15G 两种主题截图）
- [x] F4 新 worktree 的后台创建（2026-10-18）：fetch、`worktree add --no-track -b`（本地基线只是落后 upstream 时从 upstream 开）、`branch.<name>.base`、按 `.worktreeinclude` 复制被忽略的文件（APFS 克隆）；会话先出现、终端等文件夹建好再启动，失败时在会话下方说明；主进程测试 `worktree-create.test.ts`。setup 脚本跟下面 `.tr/settings.toml` 一项一起做
- [x] 浮层玻璃材质（2026-10-18，PRD §5）：新建会话面板和它的下拉菜单，“降低透明度”时回退实心；tokens.css 加 `--bg-popover` 和 `--glass-*`、`--radius-sheet / popover / button-glass`
- [x] Select 和分段按钮去掉边框，只用色块（2026-10-18，`settings/controls` 和新建会话面板）
- [x] 分段按钮共用 `ui/Segmented`，选中色块用弹簧曲线滑到新选项、宽度跟着变（2026-10-18；新建会话、总览列表 / 看板、Git 图谱 / 变更、安装 agent 选择；tokens `--motion-spring` / `--motion-duration-slide`；首次显示和尺寸变化不动画，“减少动态效果”时直接跳）
- [x] F4 `.tr/settings.toml` 脚本与端口（2026-10-19，PRD v1.26；闭环的界面 2026-10-18，PRD v1.28，Figma 16A / 16B）：`[scripts]` setup / run / archive / 可选 test（`smol-toml` 解析，未知键忽略）；第一次运行和内容改变后弹确认框列出全部命令，批准的哈希按仓库记在 `repo-scripts.json`（没有 test 时哈希与以前相同）；新 worktree 的终端里 setup 先于 agent 运行，失败时会话下方说明、“仍然启动”后照常启动，新建会话面板的“准备”写明会运行 setup；会话头 Run 按钮（开始 / 切过去 / 停止，单独的 `run` 终端会话）；每个工作目录 10 个端口、默认 41000 起（设置 · Worktree 可改起点，已分配的目录不变），`TR_PORT` 注入该目录的每个终端；Worktree 详情显示端口段；合并预检在能合并时跑 `test`，失败不能合并、取消会停掉进程；单元测试 `repo-scripts` / `ports` / `script-launch` / `script-run`，e2e `repo-scripts.spec.ts`、`settings.spec.ts`、`merge-sheet.spec.ts`（2026-10-27 已删除）、`worktree-panel.spec.ts`。`archive` 随 F15 运行（2026-10-19）
- [x] F4 本地合并（2026-10-18，Figma 05，PRD v1.21）：合并面板 ⇧⌘M（变更视图、Worktree 详情、“会话”菜单）；预检 = 领先 / 落后、`merge-tree --write-tree` 冲突检测、未提交改动、基线 upstream 未拉取、merge / rebase 进行中、基线目录的冲突改动；Squash（默认）/ Merge / Rebase，内存里建提交，基线最后一步前移（`merge --ff-only` 或 CAS `update-ref`），失败不留半截；可选合并后删除 worktree（保留分支，会话一起关闭）和推送到 origin；冲突时“交给 Claude / Codex 解决”（只放进输入行、由用户按回车，PRD v1.22）；主进程测试 `git-merge.test.ts`（临时仓库），e2e `merge-sheet.spec.ts`（05A–05C 两种主题截图；2026-10-27 随合入链路重写 e2e 时删除，合并面板的预检、冲突和测试脚本现在没有专门的 e2e，只在 `worktree-panel.spec.ts`、`attempts.spec.ts`、`pull-requests.spec.ts`、`menu-keys.spec.ts` 里打开过）。可选测试命令已接上（PRD v1.28）。以后：图谱右键合并。合并后自动归档已接上（F15，2026-10-19）
- [x] F17 右侧栏外壳（2026-10-17）：浮层卡片、会话头四个切换图标、⌥⌘B 记住上次的视图、宽度可拖拽并保存（400–1200）、跟随当前会话的 worktree；tokens.css 加 `--bg-float` 和 `--shadow-pane`；浏览器 / Git / Worktree 视图暂为占位
- [x] F5 / F17 Git · 变更视图（2026-10-17，Figma 13B2）：未提交 / 已提交（对比基线；本地基线落后时对比 origin；在基线分支本身上对比 upstream）分组、领先 / 落后、展开单个文件的 unified diff（只渲染可见行；嵌套仓库、超大文件不展开）、文件变化时每秒最多刷新一次；e2e `git-panel.spec.ts`，主进程测试 `git-graph.test.ts`
- [x] F5 行内评论（2026-10-18，Figma 03，PRD v1.23）：diff 行悬停 ＋、⇧ 点击扩成范围、⌘↵ 添加 / Esc 取消、编辑和删除；评论按 worktree 存进 workspace.json；“发给 Claude · N”合成一条说明放进输入行（不回车），“放弃”需确认；e2e `review-comments.spec.ts`
- [x] F5 并排 diff（2026-10-19，Figma 17F / 17G / 17H，PRD v1.31）：「统一 / 并排」分段（只在变更里），右侧栏 ≥ 720 才能并排，否则置灰提示并回退，选择存在 workspace.json；一段改动里删除和新增逐行配对、对面空缺用 `bg/hover` 填，hunk 横跨两栏；＋ 和评论只挂在右边（新）；e2e `diff-split.spec.ts`
- 还没测：1 万行 diff 实际滚动帧率（行已窗口化）。“创建 PR”移到 M5（F16 之后）
- [x] F17 Worktree 页签（2026-10-17）：`git worktree list` + 会话状态、未提交 `+N −M`、领先 / 落后，选中行展开详情和操作（打开文件夹 · 在此新建会话 · 复制路径 · 删除），可清理分组一键清理（只碰没有会话、已合并的）、没有会话分组逐个删除；删除在有改动、git 检查失败、分离 HEAD 有孤立提交、变基中、会话在跑时拒绝；监听 `.git` 变化 + 可见时轮询；e2e `worktree-panel.spec.ts`。以后：`worktree list -z`、lock 原因、squash / rebase 合并识别、删除时可选删分支（`branch -d`）、手动刷新和逐行错误、`core.fsmonitor=false`、我们 PTY 之外 cwd 在 worktree 里的进程。+ 已打开新建会话面板（2026-10-18）；“合并到 main…”已接上 F4（2026-10-18）；端口段显示预留的 TR_PORT 段（2026-10-18，PRD v1.28）
- [x] F17 文件页签（2026-10-17）：按需加载的目录树 + git 状态、筛选和“有改动 N”、只读预览（行号 + 改动标记）、用默认编辑器打开、右键菜单、`fs.watch` 增量刷新；e2e `right-panel.spec.ts`。还没测：1 万文件仓库首屏 < 200 ms、切换会话 100 ms 内换内容
  - [x] 文件按类型显示图标（2026-11-14，PRD v1.180，Figma 72A / 72A′）：`file-icon.ts` 查找（文件名 → 复合扩展名 → 扩展名），`file-icons.data.ts` 由 `scripts/update-file-icons.mjs` 生成；`file-icon.test.ts`，e2e `right-panel.spec.ts` 查图标在 CSP 下能加载。
- [x] F13 一键 AI 审阅（2026-10-18）：“让 agent 审阅”在变更视图底部和总览“待审阅”行（展开后 / 浮层），向 Claude 发 `/code-review`、Codex 发 `/review`；agent 忙或未就绪时置灰写明原因，已退出的先 `--resume`；e2e 在 `merge-sheet.spec.ts`（2026-10-27 已删除；「审阅方式 · agent 自带命令」现在在 `merge-chain.spec.ts`）。2026-10-19 起默认走后台审阅，这条路径留作“审阅方式 · agent 自带命令”
- [x] F13 后台审阅（2026-10-19，PRD v1.29）：主进程 `src/main/background-review.ts` 起只读的 `claude -p` / `codex exec`（登录 shell 的 PATH、提示走 stdin），diff 含未提交、未跟踪文本文件和对比基线的已提交，每段最多 40 万字符；结果落成带 P0–P3 和置信度的 F5 评论（P2 / P3 折叠、默认不勾，只发勾选的），变更视图底部显示状态、用时和花费、可取消；按 diff 哈希去重，新 diff 取消旧审阅；合并面板一行审阅状态和“先审阅”；设置 · 自动化 · 代码审阅（三个时机默认关，一轮结束用 prompt-submit / Stop + HEAD 比对）。测试：`src/main/background-review.test.ts`（真 git 仓库 + 假 CLI），e2e 在 `merge-sheet.spec.ts`（2026-10-27 已删除；后台审阅现在在 `merge-chain.spec.ts`）、`settings.spec.ts`。以后：真实 Codex 服务商上的结构化输出仍没跑通（§6.10）；审阅结果没有持久化，重启后同一 diff 会再审一次
- [x] F15 归档（2026-10-19，Figma 16D，PRD v1.30）：会话右键“归档 worktree…”和 Worktree 详情“更多”打开 16D 面板；停会话（保留屏幕快照）→ 批准后运行 `archive`（失败可“仍然归档”）→ `src/main/archive-ref.ts` 把 HEAD、暂存区、未提交和未跟踪文件存进 `refs/wavi/archive/<id>` → 侧栏、总览、⌘K 会话和 ⌘1–9 里收起；会话在运行时不能归档。⌘K“历史”恢复：文件夹在就不动，没了就 `git worktree add` 回原分支（分支没了从快照重建）并放回改动，再删 ref；agent 第一次查看时 `--resume`。设置 · Worktree“合并后自动归档”（默认关）。测试：`archive-ref.test.ts`、`archive.test.ts`（真 git 仓库）、`workspace-model.test.ts`、`entries.test.ts`，e2e `archive.spec.ts`（16D 两种主题截图）。以后：历史里删除归档、归档太久的提醒和清理、Worktree 列表里标出已归档
- 可以并行（与 git 无关）：
  - [x] F11 上下文占用与额度（2026-10-19，Figma 17，PRD v1.31）：Claude 用按次注入的 statusLine 中继（`resources/hooks/tr-statusline.sh`，串联并原样输出用户自己的 statusLine），Codex 在 hook 之后读 rollout 的 `token_count`（`src/main/hooks/codex-usage.ts`，实测见 PRD §6.7）；会话头 `context 62%`（≥ 80% 加重 + `/compact` 只放进输入行，悬停显示 token 数）和本会话厂商的额度（用得最多的窗口），点开按厂商列出；额度由主进程保存（`plan-usage.json`）、发给所有窗口；总览顶栏每个厂商一个额度标签、行里 context 列；会话头变窄依次去掉 todo 当前项 → 厂商名 → 分支名；e2e `session-meta.spec.ts`（假 claude 跑真实的 `--settings`）。真实 ChatGPT 账号的 Codex 额度响应头没在本机验证（服务商 503）。浮层精简（PRD v1.34）：context 浮层去掉明细和 /compact，额度浮层去掉来源说明。准确度（2026-10-20，PRD v1.38）：额度改为主动问账号（Claude 无头 `get_usage`、Codex `app-server` `account/rateLimits/read`，`plan-usage-poller.ts` / `account-usage.ts`），与会话读数按窗口合并，按模型的周额度，速度按最近一小时斜率，份额按 API 价格；context 刻度 / 曲线 / 预测改按 agent 自己的自动压缩点，/compact 后不留旧数；单测覆盖轮询、合并、两种答案和假 CLI，e2e 设 `TR_ACCOUNT_USAGE=off`。真实 ChatGPT 账号的 Codex 轮询没在本机验证（本机是 API key）
  - [x] F11 可视化（2026-10-19，Figma 18，PRD v1.32）：先调研 Claude Code `/context` `/usage`、Codex `/status`、ccusage、Claude-Code-Usage-Monitor、ccstatusline、CodexBar、Cline / Roo、Cursor、Warp 的做法。标签加小条（额度带“时间过了多少”竖线），点击打开 ContextPopover（80% 刻度、每轮曲线和压缩点、“大约 N 轮后”、缓存 / 输出 / 折算成本）和 UsagePopover v2（每个窗口的时间进度和用完预测、用完时显示恢复时间、各会话份额、“可能不是最新”）；额度提醒 75% / 90% / 用完各一次（设置 · 自动化，默认开）。主进程 `src/main/hooks/transcript-meter.ts` 增量读 Claude transcript / Codex rollout；测试 `transcript-meter.test.ts`、`usage-store.test.ts`、`session-meta.test.ts`，e2e `session-meta.spec.ts`（18A / 18B / 18C 两种主题截图）。以后：额度历史曲线（跨重启要落盘）、Wavi 之外的用量
  - [x] 普通终端里手动敲的 `claude` / `codex` 也有 context / todo / 额度（2026-10-19，PRD v1.33）：终端会话 PATH 最前放 shim（`resources/hooks/agent-shim.sh` + `src/main/hooks/shell-agents.ts`），交互式运行时补 `--settings` / Codex `-c`，结束时报告 `AgentExit`；zsh 用 ZDOTDIR 交接、fish 用 vendor_conf.d 保证 shim 在用户 rc 之后仍在最前；不写全局配置。测试 `shell-agents.test.ts`（真 sh 跑 shim）、`bridge.test.ts`，e2e `session-meta.spec.ts`（终端里敲 claude 出现 context 和额度，退出后消失）。以后：终端里手动启动的 agent 也驱动会话状态和通知；`alias` 到绝对路径时的被动识别
  - [x] F12 todo 进度（2026-10-19，Figma 17）：PostToolUse 的 TodoWrite / TaskCreate / TaskUpdate 在主进程里合成列表（/clear 清空，窗口重载时补发）；会话头 `3/7 · 当前项` + 只读 TodoPopover，侧栏 1px 进度线，总览 `3/7` 列。注意 Claude 2.1.303 对 Claude 5 模型默认不开 todo 工具（PRD §6.6），Wavi 不替用户打开
  - [x] F14 端口检测（2026-10-19）：有会话时主进程仍用 `src/main/browser/ports.ts` 的 `ps` + `lsof`，大约每 3 秒扫每个 PTY 进程树（不再只在浏览器页签打开时扫）；窗口订阅每个会话的最近一次结果，所以侧栏会话行和总览在重载后也能显示 `:5173`，不必先打开浏览器页签；点击在右侧栏浏览器打开，⌥ 点击用系统浏览器打开，右键结束进程。主进程只结束该会话最近一次扫描里的 pid（`sessionListener`），没有通用的杀进程 IPC。同一会话超过 2 个端口时其余收成 `+N`；e2e 在 `browser-panel.spec.ts`（关着浏览器页签时侧栏和总览出现标签、⌥ 点击、右键确认后结束）。agent CLI 自己的监听（Claude Code 的本地 socket）不列（2026-10-28，PRD v1.85，`isAgentCli` 单测）
  - [x] F17 终端视图（2026-11-12，PRD v1.176，Figma 76A / 76B）：`src/renderer/panels/terminal/`、`src/shared/panel-terminal.ts`；PTY id `panel-<worktreeId>-<n>`，tab 从 pty 守护进程的 live 列表接回；worktree 离开工作区时结束它的 shell。e2e `terminal-panel.spec.ts`（pwd 是 worktree 路径、+ 和 tab 行、关 tab 结束 shell、按 worktree 分组、重载接回、文件链接），单测 `panel-terminal.test.ts`、`store.test.ts`
  - [x] F17 iOS 模拟器视图（2026-11-12，PRD v1.176，Figma 76C / 76D）：`src/main/simulator/`、`src/shared/simulator.ts`、`src/renderer/panels/simulator/`，依赖 `serve-sim@0.1.49`。单测 `simulator.test.ts`（simctl 解析、MJPEG 拆帧、按键映射、坐标和旋转）、`validate.test.ts`；在构建出的 app 里用 Playwright 驱动真模拟器验过点按打开设置、滚动、打字、主屏幕、四次旋转、关面板后 helper 留 60 s、退出后不留进程。打包产物（`dist:dir`，Developer ID + hardened runtime）里同样验过，serve-sim 的 `.node` 和 5 个可执行文件都签成本 Team ID、`codesign --verify --deep --strict` 通过。没有 e2e（CI 没有模拟器）。以后：公证后的下载版、Xcode 27 Device Hub、构建运行按钮
  - ~~F17 新端口自动打开浏览器~~（2026-11-18 PRD v1.207 取消，作者不要自动打开）（2026-11-08，PRD v1.162）：`src/renderer/panels/browser/auto-open.ts` 跟着端口扫描，每个端口一次、重启后刷新，其他 worktree 等切过去；设置 · Worktree · 端口的开关；e2e `browser-panel.spec.ts`「opens the panel by itself」。以后再做：agent 写出的 `.html` 预览（限定在 worktree 内的协议）
  - [x] F17 浏览器页签（2026-10-17）：`WebContentsView`（每个 worktree 一个 `persist:tr-browser:<哈希>` 分区、无 preload、只允许 http(s)、新窗口要有用户操作）、每个 worktree 一个页面并记住 URL、地址框（纯数字 = localhost 端口）、worktree 内所有会话的端口条、375 手机视口、控制台错误 / 警告计数和“发给 Claude”（只放进输入行，不按回车）、页面里的应用快捷键和右键菜单、空状态 13E；菜单和对话框打开时用截图代替页面；e2e `browser-panel.spec.ts`。以后再做：截图闪烁 / MutationObserver 范围、~~本机自签名证书~~（2026-12-08 做完，v1.298）、缩放后的坐标、隐藏时暂停端口扫描、闲置页面回收、触摸和移动端 UA、按 cwd 找后台服务的端口
  - [x] 终端里的链接优先在内置浏览器打开（2026-10-18，PRD v1.16）：单击 = 右侧栏浏览器、导航到会话所在 worktree 的页面；⌘ 单击 = 系统浏览器；右键链接 = 在内置浏览器打开 · 用系统浏览器打开 · 复制链接；OSC 8 超链接同样处理，悬停显示真实地址；e2e 在 `browser-panel.spec.ts`。以后再做：设置里改默认打开方式
  - [x] 内置浏览器能登录外部网站（2026-10-18，PRD v1.18）：外部网站共用一个分区（本机 / 局域网仍按 worktree 隔离，跨类跳转换视图）；登录弹窗开成 Wavi 里的小窗口并保留 `window.opener`，⌘W 只关弹窗；页面 UA 去掉 `Electron/…` 和应用名；e2e 用 `--host-resolver-rules` 把 `site.example` 指到本机。真实 Google 登录已验证（第一次弹窗报 Google 400，第二次成功，原因未查明）
  - [x] 手机视口按钮移到浏览器工具栏，端口行只在有端口时出现（2026-10-18，PRD v1.19）；Figma BrowserBar 待同步
  - [x] 终端里的文件路径点开到文件视图预览（2026-10-18，PRD v1.17）：`src/a.ts`、`:行:列`、`#L行`、`(行,列)`、worktree 内的绝对路径，主进程确认存在且在 worktree 里才是链接；单击 = 预览并滚到那一行，⌘ 单击 = 默认编辑器，右键 = 预览 · 用默认编辑器打开 · 在 Finder 中显示 · 复制路径；e2e 在 `right-panel.spec.ts`。以后再做：按 shell 的当前目录（OSC 7）解析相对路径、OSC 8 的 `file://` 链接、目录路径在目录树里展开

## 未开始

### M5 · Git 图谱 + PR 状态 → v0.4.0
完成标准：Figma 04 还原；5000 个提交的仓库首屏 < 300 ms。外部验证到期（2026-11-16）后，按收集到的需求重新排序。
- [x] F6 / F17 Git · 图谱（2026-10-17，Figma 13B / 13H）：lane 算法 `src/shared/git-graph/lanes.ts`（增量分页、默认分支固定在第 0 列、每行向左收拢）、GraphRef 胶囊（本地 / 远程 / worktree + StatusGlyph / tag）、✓ 当前 HEAD、点 worktree 胶囊切会话、全部分支 / 仅 worktree / 隐藏远程分支、只渲染可见行、拉取（fetch，沿用用户的 ssh 配置）、ref 变化自动刷新并保持滚动位置；右键菜单有切换到会话 · 复制 SHA · 复制提交说明；e2e `git-panel.spec.ts`。5000 个提交首屏实测 75–111 ms（`git-panel-perf.spec.ts`）
- [ ] F6 右键：合并到基线 · 基于基线 rebase · 新建 worktree · 删除 worktree（F4 合并面板已有，待接到图谱右键）
- [ ] F6 / F17 Git 后续：每个 worktree 的未提交行 / 脏标记、点提交看详情、聚焦分支高亮、同一仓库的多个 worktree 共用图谱状态、`--no-textconv` 等仓库配置隔离、旧版 git 的 `-z` 兼容、分支 + 未提交合并 diff
- [x] F16 PR / CI 状态（2026-10-20，PRD v1.51，提前于外部验证到期做掉）：只用用户自己的 `gh` 登录，主进程低频查有 upstream 的分支（checks 进行中 1 分钟、打开 3 分钟、其余 10 分钟，失败退避、限流全部暂停 15 分钟）；侧栏会话行和总览 PR 列显示 `#123 ✓` / `#13 草稿 ◌` / `#9 已合并`，会话头没放（Figma 17 没有位置）；没有 gh 时只在“创建 PR”上方给一行提示。CI 失败时“让 agent 修复”把失败的检查名和 `--log-failed` 末尾按 §6.9 引用、放进输入行不按回车。外部来源：竞品（Orca、Superset、Conductor、Claude Code 桌面版、Codex app、Copilot app）都有 PR / CI 闭环，Claude Code 桌面版有 CI 栏，o#9512（应用内看 PR，15 👍）；用户更愿意复用 gh 登录而不是给 GitHub OAuth 大权限。测试：`src/main/pull-requests.test.ts`（假 gh + 临时仓库，真推送到本地 bare 仓库）、`src/shared/pull-requests.test.ts`、e2e `pull-requests.spec.ts`（截图在 `test-results/pull-requests/`）。还没在真实 GitHub 仓库上走一遍创建和修复
- [x] 创建 PR（2026-10-20）：Git · 变更底部的按钮启用——从没推送过的分支先确认再 `git push -u`，然后 `gh pr create`（标题 = 会话名，正文 = 提交说明），在内置浏览器打开；已有打开的 PR 时变成“打开 PR #N”（2026-10-21 起点了出口就算同意推送、不再确认，PRD v1.63；2026-10-27 起标题和正文由 agent 写，PRD v1.78；2026-11-10 起 Mac 上「打开 PR #N」不再是底部按钮，是 PR 行的链接和 ⌘K 的「打开 PR #N」，手机上仍是出口，PRD v1.170）

### M6 · 深化（持续）→ v1.0
完成标准：PRD §1.3 的指标全部达标，没有 P0 / P1 缺陷。
- [x] 会话在应用重启后保留（PTY 守护进程，已在 2b 期间完成）
- ~~GitHub PR 合并、应用内看 PR 评论（o#9512）~~ 移到“进行中：多 agent”的“PR 闭环”（2026-10-21，PRD v1.63）
- [x] 文件预览：长行自动换行、Markdown 渲染（2026-10-21，PRD F17 v1.59）：react-markdown + remark-gfm，HTML 经 rehype-raw + rehype-sanitize（GitHub 白名单）；链接打开内置浏览器 / 文件预览 / 标题锚点，标题行切换源码。顺带修了切换文件时短暂显示上一个文件内容的问题。纯逻辑 `markdown-model.ts`（链接解析、不越出 worktree、标题锚点），e2e `right-panel.spec.ts`（截图 `13f-markdown`、`13f-wrap`，两种主题）。Figma 13F 待补渲染态；`npm run dev` 下 worktree 图片因页面不是 file:// 加载不出、显示替代文字，安装版正常（未在真机看过）
- [x] 终端底色可改 + 导入 Ghostty / iTerm 主题（2026-10-25，PRD F7 v1.71，Figma 07b）：设置 · 外观 · 窗口的「终端底色」（跟随主题 / 自定义）和「底色值」，主题色块下的「导入主题…」；底色 + 前景 / 光标 / 选区 / 16 色原样用于终端，没有导入时前景和 16 色按底色明暗选深色或浅色一套（`shared/terminal-tokens.ts`，测试对照 tokens.css）；解析在 `shared/theme-import.ts`，读文件在 `main/theme-file.ts`；读不了的文件用原生对话框说明（这个对话框没在 Figma 里画）。测试：`color` / `theme-import` / `settings-terminal` / `terminal-tokens` / `theme-file` / `custom-theme` / `map-custom`，e2e `settings.spec.ts` 和 `appearance.spec.ts` 各一条。以后：导入后在主题色块里加一个色块、Alacritty / Kitty / WezTerm 格式
- [x] 设置 · 外观拆成 外观 / 终端 / 对话 三页（2026-11-08，PRD v1.156，Figma 66）：每页自己的预览（外观是用应用变量画的小窗口）和「恢复默认」；实色时终端、对话卡片也不透明，两个不透明度不显示。
- [x] 玻璃外壳 + 侧栏 / 右侧栏开合动效（2026-10-26，PRD v1.73 §5，Figma 第 28 节 A–F）：外壳只有深色 / 浅色两套（原生毛玻璃 + `--glass-shell`），导入主题只改终端卡片；会话头、侧栏、右侧栏标题行在玻璃上，终端、右侧栏内容、总览、欢迎页是卡片（圆角 10、间距 6）；分屏的细线换成 6 宽的玻璃缝（`SPLIT_GAP` = 6）；去掉「侧栏毛玻璃」设置。开合：`app-shell/drawer-motion.ts`（宽度弹簧 460 ms、内容滑入 + 模糊，动画中终端不重排、结束时重排一次），侧栏抽成 `SidebarDrawer.tsx`（副窗口共用）。右侧栏放不下时先变窄到 400 再浮起（`panelWidthFor`，作者拖宽右侧栏后它盖住了终端）。右侧栏打开时会话工具在它上方、窗口最右（Figma 28G / 28H，PRD v1.74：`SessionHeader` 的 `part` = full / title / tools，两种窄宽规则分开），菜单和会话头弹出层换成玻璃外壳的浮层（实色 `--float-bg` + 细边 + 高光，不用 `backdrop-filter`：在透明窗口里它会把周围一块玻璃压暗，作者发现的），弹出层画进 body。测试：`drawer-motion.test.ts`、`split-layout.test.ts`、`layout.test.ts`，e2e `appearance` / `right-panel` / `split` / `no-dead-ends` 更新了几何断言（`right-panel.spec.ts` 跑了 13 次有 2 次各挂在不同用例上，改动前 4 次全过，还没查清是不是动效的时序）；用 Playwright 逐帧量过宽度（右侧栏 0 → 508 回弹 → 486，侧栏 → 276 → 264，终端卡片每帧跟随）。没在真实桌面上看过毛玻璃的实际观感（e2e 截图里玻璃后面没有壁纸）
- [x] 启动画面 + 欢迎页入场（2026-10-29，PRD v1.98 F18 / §5，Figma 39G–39J；作者看过样稿后选 B1「聚」和 L4）：`src/renderer/public/boot.js`（不进打包，主题镜像、卡片位置镜像 `tr.boot.layout`、`window.__waviBoot.claim` 交接）+ `boot-worker.js`（OffscreenCanvas 上画约 330 个细点，主线程不参与）；欢迎页入场 `app-shell/mark-entrance.ts`（Web Animations 关键帧，纯函数）、`boot.ts`、`mark-segments.ts`，`EmptyMain` 的标志改成四段 SVG；玻璃改为显示前挂上（`main/appearance.ts`）。测试：`mark-entrance.test.ts`，e2e `smoke.spec.ts` 加交接用例。测量（Playwright，新档案，新旧交替 8 / 8 / 12 次）：首次可交互中位数 307 / 305 / 254 → 299 / 331 / 271 ms（噪声约 ±40），首帧 328–384 → 140–176 ms；录屏逐帧：改动前约 67 ms 黑框 + 33 ms 空玻璃，改动后第一帧就有玻璃和卡片。先试过用 DOM 画细点，首次可交互晚 15–75 ms，所以改成 Worker
- [ ] 孤儿 worktree 自动回收
- [x] 总览批量操作（多选后停止、关闭、发送同一条消息）（2026-10-21，随多 agent 第二批的“一题多解 + 广播”提前做完，PRD F9 v1.60）
- [ ] PRD §4 “P2 储备”中的各项

### D · 发布质量（穿插在各批次里）
- [x] 官网的下载和 GitHub 按钮换成各自的图标、放在字左边（2026-11-22，PRD v1.227 ①）：`site/src/components/home/BtnIcon.astro`（Hugeicons `download-01` / `github`），首屏、页脚和页头的下载按钮都换了
- [x] 官网图解和看板循环动画（2026-11-22，PRD v1.227 ②）：六张图解改成内联 SVG（`site/src/components/home/AgentDiagram.astro`），各自循环演一遍自己的架构；看板按 `site/src/components/home/board-cycle.ts` 的四步剧本搬卡片（FLIP），列计数、状态图形和那一条通知跟着变；两处进入视口才动、滑出暂停，减少动态效果时不循环；⌘J 每次点击重新查 `.card-needs`；看板卡片改成三行（图形 + 标题 + 右端 agent 标记 / 路径 / 状态），去掉改动量和时长，状态一律一行省略，1440×900 和 1440×800 都正好一屏
- [ ] 官网 Appearance 窗口示范（PRD v1.227 ③）：Figma 稿待作者看
- [x] 官网 `site/`：2026-11-19 换成滚动落地页（PRD v1.224，Figma「官网·新风格探究‘」frame O `1794:15463`）：页头、朱红首屏、19 家 agent 条、Agents / Board / GitHub / Windows + Appearance 四段、FAQ、下载与页脚合成一块；静态 HTML + CSS，没有动画库，脚本只留 Intel / Apple 芯片切换，FAQ 用 `<details>`；英文 `/`、中文 `/zh/`，文案在 `site/src/i18n.ts`，字体是 DM Sans / Source Serif 4 Italic / JetBrains Mono / Noto Sans SC（中文另加 Noto Serif SC 的 `所有`）的自托管子集；翻页脚本、杂志组件和杂志图片删掉，`cd site && npm test` 检查字体子集和从 `src/shared/agent-icon-svg.ts` 复制的 agent 标志。2026-11-19：页面分成十屏、每屏正好一个视口（导航加首屏等于 100svh，翻花绳随剩余高度缩放；宽屏滚动就近吸附，窄屏和矮屏按内容高度排），加入七处只播一次的动效（CSS 加一个小脚本；关掉 JavaScript 全部可见，减少动态效果只留淡入）和一处交互（看板正文的 ⌘J 键帽点按跳到下一张等你处理的卡片），PRD v1.225。还没做：中文页的派活和 GitHub 窗口画面（现在是英文界面）、文档页（Starlight）
- [x] D1 性能基线：10 / 20 个会话的内存、输入延迟、冷启动，8 小时长跑（2026-10-20，PRD §6.12）。外部背景：三家竞品都有内存 / CPU 随时间涨的 issue——o#10928（正常使用中越用越重）、o#19768（主进程每秒漏 26 MB 直到被系统杀掉）、s#3049（渲染进程 60 分钟涨到 3.2 GB 后 GC 卡死）、c#5209（2 GB 涨到 12 GB），Electron 和 xterm.js 被点名；在多 agent 这个定位上，稳定跑 10–20 个会话是前提
  - [x] 8 个会话的第一份数据（2026-10-20，假 agent，M4 Retina，修复图集之后的构建）：每个会话约 4900 行中文回滚、空闲时 Wavi 加守护进程约 1080 MB，输入延迟 p50 / p95 为 13 / 20 ms；7 个会话在后台各输出 40 行/秒时，内存峰值 1123 MB，渲染进程 CPU 6–10%；在正在输出的会话里打字为 29 / 40 ms
  - [x] F20 4 格同时在屏（2026-10-20，`split-latency.spec.ts`，TR_STRESS=1，假 agent 每格 40 行/秒，M4 Retina，WebGL，三次）：只有键盘所在那格安静时 p50 / p95 为 11 / 18–50 ms；其他三格输出时 10–13 / 19–49 ms；四格都在输出时 12–13 / 55–83 ms。p50 达到 PRD F20 的 < 16 ms，p95 有长尾（四个 WebGL 终端同帧重绘），待查
  - [x] 10 / 20 个会话和冷启动（2026-10-20，M4 16 GB，`TR_SCALE=1 npx playwright test e2e/scale.spec.ts`）：假 agent `e2e/scale-agent.mjs` 跑真实的按次 hooks、statusLine 和 transcript，像 agent 一样画标题、工具调用、彩色中文和权限框；项目是带 worktree 的 git 仓库。冷启动（启动到侧栏出现全部会话）0.45–0.72 s，目标 ≤ 2 s。内存（各进程工作集 + 守护进程；括号里是活动监视器口径的 phys_footprint）：10 个会话空闲 668（460）MB、9 个各输出 20 行/秒 570（502）MB、全部输出 617（610）MB；20 个会话 703（409）、609（535）、669（763）MB，目标 < 1.5 GB。输入延迟（按键到显示回显的那一帧）p50 / p95：10 个会话 10 / 18（空闲）、12 / 20（9 个输出）、11 / 19 ms（全部输出）；20 个会话 11 / 18、11 / 20、11 / 20 ms。p50 达到 < 16 ms；p95 多出的 2–4 ms 是“下一帧才显示”，一个会话空闲时也是 18 ms，不随会话数变。19 个会话输出时渲染进程 CPU 1.5%、主进程 0.4%、守护进程 2.8%
  - [x] 修掉的规模问题：隐藏的终端每帧整屏重画（PRD §6.3，`paused-selection.ts`）。修之前 20 个会话里 19 个输出时 p95 65–1632 ms、最长卡 1.8 s，渲染进程 CPU 6.6–11%（8 个会话那份数据里的 6–10% 也是它）；修之后见上
  - [x] 突发输出（2026-10-29，`TR_SCALE=1 npx playwright test e2e/scale.spec.ts -g burst`，M4 10 核）：20 个会话，K 个隐藏会话各一次写出 32 MB 彩色中文（假 agent 的 `b`，PTY 收多快写多快），键盘在一个安静的可见会话。**三次正式运行的 1 分钟 load 都在 5.2–8.1（> 4，同机有其他会话在构建 / 测试），数字不可靠，要在空闲机器上重跑**；各段耗时的分布在 load 5–67 的 7 次运行里一致。输入延迟 p50 / p95 / max：安静 11–12 / 16–18 / 16–19 ms；K = 3 时 13–22 / 18–94 / 20–104 ms（突发只持续 3.3–3.8 s）；K = 10 时 279–308 / 422–443 / 446–502 ms，突发 12.2–12.4 s 写完。渲染进程没有 ≥ 50 ms 的长任务，main 事件循环最长迟到 2 ms。按核计 CPU（`ps`）：守护进程 83–96%、渲染进程 47–58%、main 44–50%；总吞吐 25.7–28.5 MB/s，不随 K 变
  - 延迟拆段（测试侧计时：按键 → agent 收到 → main 的 `webContents.send` → 渲染进程收到 IPC → 屏幕出现）：K = 10 时 agent → main 的 p50 255–298 ms，main → 渲染进程 0–2 ms，渲染进程解析加出帧 7–8 ms。等待发生在守护进程这一段：它单线程处理所有会话、已饱和，可见会话的回显排在隐藏会话未确认的数据后面；每个会话最多 1 MB 未确认（`flow-control.ts`），10 × 1 MB ÷ 26 MB/s ≈ 385 ms，和 p95 422–443 ms 吻合。守护进程 JS 时间（CPU profile，K = 10）：headless 镜像解析 51%、PTY 读数的 UTF-8 解码 15%、socket 写 14%、JSON 成帧 11%；渲染进程忙的时间 86% 是 xterm 解析（隐藏终端），但它有约 60% 空闲
  - 结论和建议顺序：①按可见性区分背压（隐藏会话用小得多的水位线，或守护进程先发可见会话的数据）——直接对应测到的排队；②减少守护进程每字节的工作（镜像解析占一半；二进制帧能省掉 JSON 和解码那约 25%），提高吞吐，排队等比例缩短；main 不是瓶颈，“离开 main”本身收益小；③隐藏终端的解析只占 CPU（约半个核），这组数据里不造成延迟；④缩短回滚没有证据和突发延迟有关。另：Electron 的 `percentCPUUsage` 是按 10 个核平均的（同一段时间 4.4 对 `ps` 的 44），上面 10 / 20 个会话里的“渲染进程 CPU 1.5%”约等于单核的 15%
  - [ ] 8 小时长跑（`TR_SCALE_SOAK_MIN=480 … -g soak`，20 个会话按真人节奏循环：20–120 s 一轮、30–300 s 空闲，偶尔权限框和并行子 agent，每 20 s 切换会话、每 10 分钟开一次总览）：三次都在合盖时被结束（55 分钟、3.96 小时、21 分钟）：机器用电池，合盖就睡眠（`caffeinate -s` 只在接电源时有效），系统日志里每次都是睡眠事件之后 50–400 ms，测试启动的应用或守护进程收到 SIGTERM / 退出，没有崩溃报告。复测：20 个会话工作时 SIGTERM 守护进程，应用 0.1 s 内拉起新的、继续运行（但那些会话结束了）。要跑满 8 小时得接电源、开着盖子。最长的 3.96 小时：热身约 1 小时（回滚填满）之后，渲染进程 JS 堆平均 65 MB（+1 MB/h）、主进程 11 MB，不涨；各进程工作集之和平均 1.18 GB，不涨（−98 MB/h，部分被压缩）；守护进程约 160 MB；footprint 在 1.2–1.5 GB 之间来回（拟合 +29 MB/h，噪声大），最高 1.51 GB，大头记在 GPU 进程上。平均 CPU：渲染 0.7%、GPU 0.3%、主进程 0.2%、守护进程 1.3%。没看到泄漏；完整 8 小时还没跑成。长跑现在按进程类型拆 footprint（一次 10 个会话的试跑里 0.71 GB 中 GPU 进程占 0.44 GB），被中断时也写出汇总
  - [x] hook 大载荷不再堵终端输出（2026-10-29）：守护进程转给 app 的 hook 和终端字节走同一条 JSON-lines socket，一个几 MB 的 PostToolUse（Read 的文件、Bash 的输出、Write 的内容）会让所有终端的输出排在它后面。`src/shared/hook-payload.ts` 的 `trimHookPayload` 只动 `tool_input` / `tool_response`：长字符串留开头和结尾（输入开头 20 000 字、响应结尾 16 000 字即 Bash 检查读的尾部、Codex 的 `Exit code:` 在开头），响应里的列表留 100 项，todo 工具原样，Codex apply_patch 只留 `*** … File:` 行；守护进程转发和写 journal 前裁一次，`normalizeHook` 入口再裁一次（幂等，覆盖 app 自己的 hook socket）。同一次工具调用的 PreToolUse / PermissionRequest / PostToolUse 裁成同一个 input，权限框和 tool-end 仍按 `toolCallKey` 配对。`LineReader` 原来每来一块都从缓冲区开头重新找换行：64 字一块时 1 / 2 / 4 MB 的帧要 1.8 / 6.6 / 27.5 s；改成未完的帧按块存、只在新块里找换行，8 MB 测试在 2 s 内。
  - [x] 终端快照不再卡主线程（2026-10-29）：main 存快照改用 `fs/promises`（先写临时文件再改名，同一会话的写入排队，排队中的旧快照被新的取代），读快照改成异步 `load`（去掉 `loadSync` 的同步 IPC，渲染进程和 main 都不再等最大 2 MB 的读盘）；退出时等在途写入，最多 2 s。渲染进程和守护进程的“安静 3 s / 30 s 再存”不再每个输出块重设计时器，只记最后输出的时间，到点没安静够就补等剩余时间（`src/shared/quiet-timer.ts`）
  - [x] 侧栏选区色块不再每次渲染都量行（2026-10-29，`SelectionDrop.tsx`）：以前侧栏每次 commit（任何会话的状态 / 当前动作变化）都查询并读取在显示的行的位置，强制同步布局一次；现在只在显示的会话变化时量，其余由项目分组和行上的 ResizeObserver 跟随（布局之后触发，不强制布局），没变的帧不写样式。4 格分屏、600 次会话 patch（假数据，每 16 ms 两次）的 Chrome trace：强制布局 300 → 0 次（150 → 0 ms），渲染进程布局合计 221 → 140 ms；折叠项目、改窗口宽度后色块仍贴着行。动画帧仍写 width / height：换成 scale 会把 1px 边光、阴影和圆角一起拉伸，12 px 的水珠会失去边光
  - [x] 小项（2026-10-29）：启动时用 Electron 的 `process.getSystemVersion()` 判断 macOS 26，不再同步跑 `sw_vers`；Liquid Glass 原生模块没加载上时退回 vibrancy；workspace 和 session-meta store 没有变化时返回原 state，不再通知全部订阅者
  - [x] 按可见性区分背压（2026-10-29，上面突发输出的建议①）：不在格子里显示的会话在途输出上限从 1 MB / 250 KB 降到 128 KB / 64 KB（`flow-control.ts`；下限不小于渲染进程 32 KiB 的 ack 批量），渲染进程把每个终端是否显示经 `pty.setVisible` 告诉 PTY host，新建、重连、重启的进程先按显示算；旧守护进程忽略这条请求。同机交替跑 main 和本分支各两轮（load 3.8–7，测试自己就把 load 推过 4）：K = 10 输入延迟 p95 从 418 / 422 ms 降到 58 / 60 ms，K = 3 为 19–24 → 23–24 ms，安静 18–19 ms 不变；刷屏写完 K = 10 为 12.5–12.6 → 11.5–14.7 s，K = 3 为 3.5 → 4.3–4.4 s。按 review 调高隐藏下限后再测一轮（load 3.6–4.0）：K = 10 p95 51 ms、K = 3 p95 20 ms，吞吐 34 MB/s
- [ ] D1b 渲染包拆分（原在 D1）
- [ ] D2 可访问性：弹窗焦点锁定、状态变化朗读、更明显的焦点框
- [ ] D3 测试：真实 agent 和打包测试做成每晚任务；故障注入测试；去掉固定等待
  - [x] CI 上只在 runner 失败的 3 个 e2e（2026-10-17）：字形采样不再包含提示符行（单行提示符时命令会打在那一行）；持久化测试改用假 `claude`（runner 上没有真 CLI，启动行一闪而过）、窗口尺寸取在 1024×768 屏幕之内
  - [x] CI 上又有 2 个只在 runner 失败的 e2e（2026-10-18）：runner 的 shell 是不支持 bracketed paste 的 bash 3.2，“发到终端”的多行文本被逐行执行——程序没开 bracketed paste 时改为压成一行插入；1024 宽屏上右侧栏是浮层、盖住会话头的 Git 图标，测试改点面板自己的关闭按钮；顺带修了改动后 300 ms 内重新载入会读回旧 workspace.json 的问题（读取前先写盘）
  - [x] `cjk-input.spec.ts` 合并后偶发失败（2026-10-20）：原因在测试回放输入法事件的方式，不在应用代码。回放的按键没被页面处理时会退回 macOS，被本机的输入法（豆包拼音）提前结束组合输入；按键和输入法文字分两次送出时，xterm 的 `setTimeout(0)` 可能先跑。现在两者一起送出，页面把 229 按键标成已处理；被外部打断的那一轮作废重来（最多 5 次），只在干净的一轮上断言；键间的固定 10 ms 改为等待已排队的计时器。`--repeat-each=10` 连跑三轮 390 / 390 通过
  - [x] main 上 CI 从 2026-10-19 起一直红，4 个 e2e 只在 runner 失败（2026-10-20）：都是测试问题，不在应用代码。macOS 在窗口第一次显示时把它塞进屏幕（runner 是 1024×768），在那之前调用的 `setSize(1440, 900)` 会被撤销；显示之后再设，宽度即使超出屏幕也会保留（本机屏幕 1470 宽，所以一直是绿的）。窗口停在 1024 宽时右侧栏是浮层：会话头宽度不变（`session-meta` 的窄会话头）、盖住会话头的视图图标（`right-panel`，偶发，取决于显示和 setSize 谁先）和终端中间（`menu-keys` 点终端中心）；侧栏最多显示 1024 − 560 = 464（`smoke`）。新增 `e2e/launch.ts` 的 `setWindowSize`：等窗口可见再设尺寸，并等页面拿到新宽度，12 个原来直接 `setSize(1440, 900)` 的 spec 都改用它；`smoke` 也用它，并补上窄窗口里侧栏让出主区最小宽度的断言；`menu-keys` 改点终端左上角。把默认窗口临时改成 1024×768 能在本机复现原来的失败；4 个 spec `--repeat-each=5` 180 / 180 通过
  - [x] `browser-panel.spec.ts` 的“隐藏的页面交还键盘”在作者用着电脑时连续失败（2026-10-21）：不是回归，`src/main/browser` 自 v0.3.0 没改过，失败的第一步只是在主进程里对页面调 `focus()` 再读 `isFocused()`。macOS 只在 key 窗口里报告哪个视图有焦点（测试窗口不是 key 时两边都是 false）；原来靠页面的 `focus()` 顺带激活应用，而 macOS 14 起激活只是请求，有人正在别的应用里操作时会被拒绝，于是 5 秒后超时。现在先把应用窗口设为 key（最多等 15 秒），做不到时直接说“macOS kept another app in front”，不再是看不出原因的超时。本机空闲时连跑 3 轮 45 / 45 通过；访达被切到前面时能恢复；窗口隐藏时给出新提示。被拒绝本身没能在本机复现（要有人在别的应用里真的打字，脚本合成输入需要辅助功能权限）
- [ ] D4 安全：CSP 补 `base-uri` / `object-src` / `form-action`；IPC 事件不传整份文件内容
- [ ] D5 自动更新（签名和公证移到“外部验证”，需要 Apple Developer 账号）
- [ ] D6 代码健康：测试钩子不进正式包、清理重复常量和废弃别名

## 已取消

- ~~F1 输入栏~~（v1.2，2026-10-16）：终端就是全部输入面，按键直接进 PTY。
- ~~F3 应用内作答（PromptBar）~~（v1.2）：权限请求和提问只用来标记“等你处理”，在 TUI 里作答。
- ~~渐变 / 图片背景~~（v1.2）：终端底色只跟随浅色 / 深色主题。v1.189 起整窗可以铺用户自己的背景图片（终端字符格仍不画图）。
- ~~侧栏“等你处理”置顶队列~~（v1.1）：会让会话离开所属项目、在列表里跳来跳去；改由总览、⌘J、通知和 Dock 角标提示。

## 待作者手动确认

2026-10-20 能自动化的已写成 e2e；剩下的整理成人工清单 A–E，一次走完约 9 分钟，清单在作者的「Wavi 待办清单与优先级」文档里。

- [ ] 启动画面和欢迎页入场在作者的机器、真实档案和打包后的 app 上的观感（PRD v1.98）：细点能不能看清、聚拢的节奏、黑框是否真的没了
- [x] 在应用里运行 `vim`、`htop`、`less`（2026-10-20，`tui-apps.spec.ts`：vim、less、top 通过；本机没装 htop，那个用例自动跳过）
- [ ] 真实桌面：关闭按钮隐藏窗口、Dock 恢复；⌘Q 后 agent 继续运行；⌥⌘Q 弹出确认。逻辑已由 `lifecycle`、`quit-keeps-agents`、`menu-keys` 覆盖，剩清单 B：全屏下关闭、原生确认框的样子
- [ ] 系统通知、点击通知跳转、Dock 角标。主进程的真实链路已由 `notifications.spec.ts` 覆盖，剩清单 D：横幅的样子和通知权限
- [ ] 玻璃外壳在不同壁纸上的观感、侧栏 / 右侧栏开合动效的手感（只能人工，清单 E；原「侧栏毛玻璃开 / 关」已没有开关）
- [ ] 真实键盘按菜单里的快捷键（⌘N、⌘\、⌘F、⌘J 等）只触发一次（菜单和渲染进程都接这些键，重复的一次会被丢掉）。`menu-keys.spec.ts` 已覆盖，剩清单 C：用真键盘按 30 秒
- [ ] 下载后 Gatekeeper 提示与 `xattr -cr` 流程（清单 A）。结果决定 README 里“仍要打开”那句备选说法对不对
- [ ] Codex 在真实模型下的表现（`TR_E2E_AGENTS=codex TR_E2E_CODEX_REAL=1`）。用例已有，会花额度，跑之前要作者同意
- [ ] F19 真机：从 Finder 把一张图和一个文件拖进 Claude 会话、再拖进 Codex 会话；⌃⇧⌘4 截到剪贴板后 ⌘V；⌘⇧4 截图后直接拖角落的缩略图（应放进 `wavi/attachments/drop-*` 下的副本）。应各出 `[Image #N]`，文件保留成路径
- [ ] 额度真的用完时走一遍“恢复后发送‘继续’”（要真实账号用完，跑之前要作者同意）：Claude 订阅账号上 2.1.304 的 `autoContinueAtUsageLimit` 倒计时和 `/rate-limit-options` 菜单是否如二进制所读（PRD §6.6）、Wavi 遇到时是否不发；Codex 用 ChatGPT 账号时 `usage_limit_reached` 的 rollout 和换模型弹窗（本机是 API key，只用模拟模型测过）
- [ ] 连续自用一周，状态没有卡死（2026-10-20 修了一个必现的卡死：⌘Q 后重开；同日按模拟压测修了多个对话框、子 agent、后台 agent 下的错状态，PRD §3.1）
- [ ] 真实 Claude Code 下核对模拟器的几条假设（会花额度，跑之前要作者同意）：一批里两个新域名的 WebFetch 同时请求权限、依次回答；前台 Task 的子 agent 请求权限时标题是否停在 `✳`；后台 agent 在一轮结束后请求权限；agent teams 成员的 `worker_permission_prompt`，以及 tmux / iTerm 分屏模式的成员进程的 hook 会不会记到 lead 的会话上

## 已知问题

- 没有 hook 时（Codex 的 hook 信任没拿到、Claude 的 hooks 不工作）API 报错看起来和一轮正常结束一样（都是空闲）。
- 20 个会话都填满 1 万行回滚时 footprint 在 1.2–1.5 GB，贴着 PRD §1.3 的 1.5 GB，大头记在 GPU 进程上（D1）。要省可以从回滚长度和隐藏终端的 GPU 资源入手。
- 隐藏终端不重画的补丁（`paused-selection.ts`）读 xterm RenderService 的三个内部字段，升级 xterm 时要复测（`TR_SCALE=1 TR_SCALE_PROFILE=1 … e2e/scale.spec.ts`）。
- 终端在尺寸回调里同步补画（`xterm-surface.ts` 的 `paintNow`）调用 RenderService 的 `_renderRows`。升级 xterm 时用 `e2e/terminal-flicker.spec.ts` 复测。
- 状态规则依赖 Claude Code 2.1.304 的标题：有对话框时 `✳`、在跑时 `◐` / `◑`（PRD §6.6）。CLI 改了要用 `scripts/spikes/` 和模拟器复测。
- 用户自己在 alias 里追加 `--settings` 会让我们的 hooks 失效（只认最后一个）。
- Codex 只在第一条 prompt 时才发 SessionStart，也没有 SessionEnd / Interrupt 事件；它的启动和中断靠屏幕与标题判断。
- 启动标记（OSC 7771）没有鉴权，恶意输出最多伪造一张“已退出”卡片。
- PTY 守护进程不处理截在 attach 点上的半个转义序列（会显示成一次文本）。
- 应用没开着时注销或重启，守护进程得不到通知：没连着应用的会话，最后 30 s 内变了的屏幕不写盘（唯一一次实测的真实重启里，守护进程没收到能记下来的 SIGTERM）。
- 机器负载很高时，几个依赖时序的 e2e 会偶发失败（D3）。跑 e2e 时有人在这台机器上打字，键盘输入会进到测试窗口里，这种情况测试兜不住。
- ⌘B / ⇧⌘B / ⇧⌘M 按物理键位（`e.code`）判断，其余快捷键按字符（`e.key`），Dvorak、AZERTY 等布局下会错位。
- 输入法候选窗开着时，只由菜单处理的快捷键（⌘N、⌘O、⌘W、⌘F、⌘,、⌘+ / ⌘- / ⌘0）可能不起作用。这是从 Chromium 源码推断的，等中文输入真机清单第 7 步确认。
- 重开应用后，接回的 agent 在下一个 hook 到来前显示“空闲”（状态不跨重启保存）。
- “恢复后发送‘继续’”的预约只在窗口页面里：⌘Q、重启应用或重新载入后就没了，额度恢复时不会发送（关窗口只是隐藏，不影响）。
- WebGL 图集保护每次重建会卡一帧（80–110 ms），而且读的是 addon 的内部字段；窗口重新获得焦点时原有的“原地清空图集”修不好已经合并的图集（有保护之后不会再合并）。
- CHANGELOG 0.3.0 里“额度要等第一次回复后才出现”在 PRD v1.38 之后已经不准确。

## 风险与待定项

| 风险 / 待定项 | 应对 | 状态 |
|---|---|---|
| Claude / Codex 新版本改变 hook 或 TUI 行为 | 按 CLI 版本区分策略；保留实测脚本 `scripts/spikes/` 和 fixtures 以便复测 | 持续 |
| hook 丢事件导致状态卡死 | 进程存活检查、超时降级、标题和屏幕兜底、`idle_prompt`、守护进程补放；会话模拟器回放（丢 5% hook 时显示错误最长 7 s） | 已处理，模拟压测 + 自用验证 |
| Codex hook 信任机制 | 用 `-c hooks.state` 按次固定我们自己的 hash | 已决定（PRD §6.7） |
| Apple Developer 账号 | 已到位，v0.4.0 起发布版签名并公证 | 已解决（2026-10-20） |
| xterm 7.0 正式版 | 发布后升级 xterm 和全部 addon（含守护进程用的 headless），删掉 `atlas-guard.ts`（PRD §6.3） | 等上游 |
| 楔子假设不成立（中文开发者没有信号） | 外部验证开始后第 4 周按 PRD §1.5 换楔子，或回到个人工具 | 外部验证延后到 M5 / M6 之后 |
| `claude -p` 被单独计费（“programmatic usage”） | 两份调研的说法不一致：一说从 2026-06-15 起按 programmatic 计费，一说宣布后又暂停了。F13 后台审阅用的是 `claude -p`；额度轮询不发模型请求，应该不受影响。先查清官方现状，再决定审阅要不要在设置里写明 | 待查 |
| 原生产品吸收“开会话、看状态” | 不在这一段上竞争：做跨 Claude / Codex 的审阅、验证、合并（PRD §1.2 v1.48） | 已决定 |
| Gemini / Qwen / Pi 按 Esc 中断后可能一直显示运行中 | 6 s 空闲标题自愈改为只对 Claude（PRD §3.1），因为别家的普通标题在长思考时也不转圈、会被误判空闲；代价是这几家中断时若不发 Stop / AfterAgent，要到下一轮才回到空闲。三家都没在真 CLI 上测过（PRD §6.15）：各开一轮按 Esc，看 hook 日志有没有 Stop / AfterAgent，再决定要不要给它们单独的兜底 | 待实测 |
| 许可证合规 | 借用的代码逐文件登记在 `THIRD_PARTY_NOTICES.md` | 持续 |

## 设计稿与里程碑

| Figma 屏幕 | 里程碑 | 状态 |
|---|---|---|
| 01 运行中 | M1 + M2 | 已还原 |
| 02 等你处理 | M2 | 部分还原（PromptBar 已取消） |
| 03 变更审阅 | M4 | 未开始 |
| 04 Git 图谱 | M5 | 未开始 |
| 05 合并预检 · 冲突 | M4 | 未开始 |
| 06 新任务 | M4 | 已被 15 取代 |
| 07 设置 · 外观 | M3 | 已还原 |
| 08 浅色模式 | M3 | 已还原 |
| 09 侧栏 · 项目与会话入口 | 2b | 已还原 |
| 10 会话生命周期 | 2a | 已还原（卡片在 v1.2 去掉） |
| 11 v2 总览 | 2b | 已实现，待验收 |
| 12 会话头：ctx % · todo · 端口 · PR | M4 并行 / M5 | 已被 17 取代；PR 标签按 F16 做在侧栏和总览（17 的会话头没有位置），Figma 待补 |
| 17 会话指标（context · todo · 额度）+ F5 并排 diff | M4 | 已实现，待验收（2026-10-19） |
| 18 context 与额度可视化 | M4 | 已实现，待验收（2026-10-19） |
| 13 右侧栏：浏览器 · Git · Worktree · 文件 | M4 | 已设计，待作者确认 |
| 15 新建会话（⌘N，玻璃材质） | M4 | 已实现，待验收（2026-10-18） |
| 21 主区分屏（F20；Figma 的 20 节是 F19） | 多 agent 第二批 | 已实现，待验收（2026-10-20） |
| 冲突雷达：总览冲突列、浮层标题栏、Worktree 行和详情、“让 agent rebase”（还没有 Figma 节） | 多 agent 第二批 | 未设计，照现有样式实现（2026-10-21），待补 Figma |
| 广播的批量条（还没有 Figma 节） | 多 agent 第二批 | 未设计，照 15 / 11 v2 现有样式实现（2026-10-21），待补 Figma |
| 派活与回报（F21）：确认条、侧栏子会话和连线、会话头“由 … 派出”（Figma 第 40 节）；总览“派出的会话”、待送报告条照 11 v2 / 脚本条现有样式 | 第三批 | 已设计并实现（2026-10-29，PRD v1.99） |
| 30 已合并的 worktree · 合并面板只写结果（30A–30G，含浅色） | 合入链路 | 已实现（2026-10-27） |
| 「Git 操作 · 会话头一个按钮」页 120 `2041:3`（第一稿）· 120′ `2047:2308`（定稿：会话头按钮 B1–B12、⌄ 菜单、悬停提示、结果提示、Git · 变更 去掉出口区，含浅色） | 会话头 git 按钮（PRD v1.257） | 未实现 |
| 73 合入链路 v2（Section `1150:53245`，35 帧 73A–73J、73K1–73K9）：已看、⋯ 菜单、状态行、同步和停着的 rebase、失败的步骤、提交…、⌘K 的 Git 组、查询失败；73K 是审阅修复后补的同步没跟上、hook 失败、勾选锁住、没有勾选文件、PR 冲突、远程有新提交、合并面板推到 upstream | 合入链路 v2 | 已实现，待作者确认（2026-11-10，作者还没看过这一节；73K 2026-11-11 补画，和代码不一致处见「合入链路 v2」） |
