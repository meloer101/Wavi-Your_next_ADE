# Changelog

All notable changes to Wavi (named Terminal Reborn until v0.1.1). Format: [Keep a Changelog](https://keepachangelog.com/), versioning: [SemVer](https://semver.org/).

## [Unreleased]

## [0.26.0] - 2026-12-08

Worktree tabs in a header row above the cards; agents can drive the built-in browser, and 标注 marks up a page for them; DeepSeek Harness joins as an agent; hover cards on the Git graph and the Worktree view; icons back to Hugeicons line icons and agent marks back to one colour.
会话头搬到卡片上方并按 worktree 分标签页；agent 可以操作内置浏览器，「标注」把截图标好发给 agent；新增智能体 DeepSeek Harness；Git 图谱和 Worktree 视图有悬停卡；图标换回 Hugeicons 线条，agent 标志换回黑白单色。

### Sessions and layout / 会话与布局
- The sidebar has one row per worktree and its sessions are tabs in the main area: + or ⌘T opens one, ⌃Tab and ⇧⌘[ ] switch, tabs drag, rename and have a menu.
  侧栏一行一个 worktree，会话是主区顶上的标签页：+ 或 ⌘T 新开，⌃Tab、⇧⌘[ ] 切换，标签可拖动、重命名，有右键菜单。
- The session header is a 42-high row on the window above the cards, sharing its centre line with the traffic lights; context and usage are one header chip.
  会话头是卡片上方、窗口底色上 42 高的一行，和红绿灯同一中线；context 和额度合成一个标签。
- The selected session and the active tab are a raised glass chip; the collapsed sidebar's waiting hint opens the sidebar.
  选中的会话和当前标签是凸起的玻璃块；侧栏收起时「N 个会话需要你」点开侧栏。
- A task card with a session opens 进度's session overlay.
  任务看板上有会话的卡片，打开时显示进度页的会话浮层。

### Agents / 智能体
- DeepSeek Harness (`dsh`) is a new agent: GUI over ACP, CLI through `dsh-tui`.
  新增智能体 DeepSeek Harness（`dsh`）：GUI 走 ACP，CLI 走 `dsh-tui`。
- The `wavi run` fan-out graph is drawn for Codex and ACP agents too; a message sent while the agent starts or wakes is the next turn, not queued.
  Codex 和 ACP agent 的 `wavi run` 也画派发树；agent 启动或唤醒时发出的消息直接作为下一轮，不再排队。

### Browser / 内置浏览器
- `wavi browser …` lets an agent open, read, click and type in the built-in browser, even with the right panel closed.
  `wavi browser …` 让 agent 在内置浏览器里打开、读取、点击和输入，右侧栏关着也行。
- 标注 (⇧⌘E) marks elements and regions on a page screenshot and sends the numbered picture with notes to the agent.
  「标注」（⇧⌘E）在页面截图上标元素和区域，把带编号的截图和说明发给 agent。
- `.html` files in a worktree preview in the built-in browser; self-signed https dev servers on this machine open.
  worktree 里的 `.html` 文件在内置浏览器预览；本机自签名 https 开发服务器可以打开。

### Git and files / Git 与文件
- Hover cards on the Git graph's commits and branch pills and on each Worktree view row; the commit card shows the whole body, scrolling inside.
  Git 图谱的提交和分支胶囊、Worktree 视图每一行都有悬停卡；提交卡显示完整正文，卡内滚动。
- The file preview colours code by its language, the same colours as code in GUI chats.
  文件预览按语言给代码上色，和 GUI 对话里的代码同一套颜色。

### Look / 外观
- Icons are Hugeicons stroke-rounded line icons at stroke 2; agent marks are one colour again; the GUI composer has no colour rim.
  图标换回 Hugeicons 线条图标（描边 2）；agent 标志换回黑白单色；GUI 输入框去掉彩色边。
- The full-screen sidebar WAVI is a knocked-out plate; the boot animation always plays to the end without stutter.
  全屏时侧栏的 WAVI 是反白牌；启动动画不再卡顿，总是放完。

## [0.25.0] - 2026-12-06

Idle GUI sessions free their agent after an hour; the 设置 · 指令 page edits each agent's user-level instructions; task-board cards for every session; chrome agent marks; a large dead-code sweep.
空闲的 GUI 会话一小时后释放 agent 进程；设置 · 指令 可以改每个 agent 的用户级指令；看板任务卡覆盖所有会话；镀银 agent 标志；一次大范围的死代码清理。

### Sessions / 会话
- A GUI session idle for an hour releases its agent process; it stays in the sidebar and resumes the same conversation on the next send, model change or rewind.
  GUI 会话空闲一小时后释放 agent 进程，会话留在侧栏，下次发消息、改模型或回退时在原对话上重新启动。
- Files sent in a GUI message are file chips over the bubble, not paths in the text; the empty session's welcome mark is drawn without the solid circle.
  GUI 消息里发送的文件画成气泡上方的文件块，不再是正文里的路径；空会话欢迎语前的标志去掉了实心圆底。
- The Claude context label hides after a compaction that keeps messages (Claude Code 2.1.337 reports 0 %) until the next reply.
  Claude 压缩上下文并保留部分消息后（Claude Code 2.1.337 报 0 %），context 标签隐藏到下一次回复。
- Reopened GUI sessions no longer fail with "session already exists"; a slow reattach after a restart no longer replaces the running session.
  重新打开的 GUI 会话不再报「session already exists」；重启后重连慢时不再替换正在运行的会话。

### Board and tasks / 看板与任务
- Sessions made outside the board get a card, plain `wavi run` adds a sub-card, and a split child grows out of its parent; the new-card box is the chat composer with attachments.
  看板外新建的会话也有卡片，普通 `wavi run` 加一张子卡，拆分出的子卡从父卡长出来；新建卡片的输入框换成对话输入框，可带附件。
- The 派出的会话 section and 同任务多解 are removed.
  去掉「派出的会话」一节和「同任务多解」。

### Settings and look / 设置与外观
- 设置 · 指令 edits each installed agent's user-level instruction file; a failed settings save sends a notification.
  设置 · 指令 可以编辑每个已安装 agent 的用户级指令文件；设置写盘失败时发通知。
- Agent marks are chrome-plated, 16 px at the smallest (16 pt on the phone), and shown in the new-session agent menu; the sidebar selection is a background with a hairline, no tree lines.
  agent 标志改成镀银，最小 16 px（手机最小 16 pt），新建会话的 agent 菜单里也显示；侧栏选中改成底色加细线，去掉树状连线。

### Maintenance / 维护
- Dead code removed across the app, the phone and the website; `npm run check` now runs knip and fails on unused CSS, tokens and i18n keys.
  清理桌面端、手机端和官网的死代码；`npm run check` 加入 knip，并检查未使用的 CSS、token 和 i18n 文案。

## [0.24.0] - 2026-12-03

A new look with one appearance, a chrome logo and chrome accents; git becomes one button in the session header; the board gets a 任务 tab of sticky notes for a leader agent to split and dispatch.
新外观：只剩一种外观，镀银 logo 和镀银强调色；git 变成会话头的一个按钮；看板新增「任务」页签，在便利贴上写任务，交给主理人 agent 拆分派发。

### Appearance / 外观
- One appearance: an opaque window in a light and a dark palette (Liquid Glass, solid glass, background images and the full-screen light field are gone), Phosphor Fill icons, and Appearance / Terminal / Chat settings on one page; the theme picker (follow system / light / dark) and the chat font weight stay.
  只剩一种外观：不透明窗口，深浅两套配色（去掉 Liquid Glass、实心玻璃、背景图片和全屏光场），图标换成 Phosphor Fill，设置的外观 / 终端 / 对话合成一页；主题（跟随系统 / 浅色 / 深色）和对话字重保留。
- A new chrome WAVI logo; the boot screen and the welcome page open with one combined entrance.
  新的镀银 WAVI logo；启动画面和欢迎页合成一段出场动画。
- Chrome as the accent: the send button, the selected session in the sidebar, and the composer's border while you type. Each project's folder icon in the sidebar gets its own colour.
  镀银做强调色：发送按钮、侧栏选中的会话、输入时的输入框边框。侧栏每个项目的文件夹图标有自己的颜色。
- Your message bubbles, the composer and the message edit box have smooth (superellipse) corners.
  你的消息气泡、输入框和改消息的编辑框换成平滑的 superellipse 圆角。

### Git
- Git is one button in the session header, one git operation per click (commit, pull, push, merge, create PR, review); the Git panel keeps only the graph, and the Changes tab, background reviews and PR auto-fix / auto-merge are gone.
  git 改成会话头的一个按钮，一次点击只做一件 git 操作（提交、拉取、推送、合并、创建 PR、审阅）；Git 面板只留图谱，去掉变更页签、后台审阅和 PR 自动修复 / 通过后合并。
- 创建 PR can be undone: before it is sent (at least 5 s), and for 8 s after it is created (closes the PR and deletes a branch that click first pushed).
  创建 PR 可以撤销：发出前至少留 5 秒；建好后 8 秒内撤销会关闭 PR，并删掉这次点击第一次推送的分支。

### Board / 看板
- A 任务 tab: sticky notes on an infinite canvas, a leader agent per root note that splits and dispatches it (`wavi task`, `wavi run --task`), free dragging, marquee select, context menus, undo, and agent · model · effort when creating. Closing a session removes its notes (⌘Z brings them back).
  「任务」页签：无限画布上的便利贴，每张根卡有一个主理人 agent 负责拆分和派发（`wavi task`、`wavi run --task`），可自由拖动、框选、右键菜单、撤销，新建时选 agent · 模型 · effort。关闭会话时它的便利贴一起删除（⌘Z 可恢复）。
- Board columns keep their header height.
  看板各列的列头高度保持一致。

### Sidebar / 侧栏
- Collaboration groups fold: a main session's dispatched members collapse into one line until opened (sidebar, board and phone); right-click a folded main session to close all N sessions at once.
  协作队伍默认折叠：主对话派出的成员收成一行，点开才显示（侧栏、看板、手机）；右键收起的主对话可以一次关闭全部 N 个会话。
- Session rows are always two lines, and times no longer say "ago".
  会话行固定两行，时间不再写「前 / ago」。
- 更新 shows only when a new version is out; the version and Check for updates moved to the bottom of the settings navigation.
  侧栏「更新」只在有新版本时出现；版本号和检查更新挪到设置导航底部。

### GUI sessions / GUI 会话
- Between two of the agent's texts, its tool calls and thinking fold into one summary line; icons show when opened.
  agent 两段文字之间的工具调用和思考收成一行摘要，展开后才显示图标。
- Images agents return show in the chat, and every thumbnail (sent, returned, or still in the composer) opens a zoomable preview.
  agent 回传的图片显示在对话里；所有缩略图（发出的、回传的、输入框里还没发的）都能点开缩放预览。
- Claude's task list is back, and the task list and question cards sit as trays on the composer.
  Claude 的任务清单恢复；任务清单和提问卡片改成贴在输入框上的托盘。
- Desktop chats no longer draw the agent mark or your picture.
  桌面对话不再画 agent 图标和你的头像。
- Stopping a Claude GUI turn no longer leaves the session shown as running.
  停止 Claude GUI 会话的一轮后，侧栏不再一直显示运行中。

### Usage / 额度
- Plan usage and context are 40-tick gauges on desktop and phone, with a tick for how much of the window has passed; the phone shows per-model windows too.
  额度和 context 改成 40 根刻度条，桌面和手机一致，套餐窗口带一根表示时间过了多少的粗刻度；手机也显示按模型的窗口。

### Panels and terminal / 右侧栏和终端
- The right panel is remembered per session; a new session opens with only its main area.
  右侧栏按会话记住；新会话只显示主界面。
- In full screen with the sidebar folded, the header's fold button lines up with the terminal text.
  全屏且侧栏折叠时，会话头的折叠按钮和终端文字左对齐。
- A right-click on a terminal link opens only the link menu.
  终端里右键链接只弹出菜单，不再同时打开网页。

### Dispatch / 派活
- `wavi send` reaches a Claude session after Wavi restarts, and says whether the message was delivered.
  Wavi 重启后 `wavi send` 仍能送进 Claude 会话，并说明有没有送到。

### Phone / 手机
- The phone's thinking and tool rows follow the desktop's summary lines.
  手机的思考行和工具行与桌面的摘要行一致。

## [0.23.0] - 2026-11-25

Wavi can claim GitHub issues on its own, the interface is set in Google Sans one step larger, and Wavi keeps the Mac awake while it runs.
Wavi 能自动领取 GitHub issue；界面字体换成 Google Sans 并整体大一号；Wavi 运行时让 Mac 保持唤醒。

### GitHub issues / GitHub issue
- Settings · Automation has a GitHub issue section (off for every project by default): Wavi claims new issues from people with write access (others once such a person labels them), opens a session per issue, runs the project's acceptance command, and reports in Git · Changes; 批准 squashes it into the base with `Closes #N`, reviews and pushes.
  设置 · 自动化新增「GitHub issue」一段（每个项目默认关）：有写权限的人提的新 issue 直接领取（其他人的等有写权限的人打 label），每个 issue 开一个会话，跑项目的验收命令，在 Git · 变更 里汇报；点「批准」后 squash 合并到基线（带 `Closes #号`）、审阅并推送。

### Appearance / 外观
- The interface font is Google Sans, the sidebar's times, models, shortcuts and counts included (tabular numbers), and interface type is one step larger.
  界面字体换成 Google Sans，侧栏的时间、模型、快捷键和计数也一样（等宽数字）；界面字号整体大一号。

### GUI sessions / GUI 会话
- Chat tables keep short cells on one line, give long ones a minimum width, and leave 24 px between columns.
  对话里的表格：短单元格不换行，长单元格有最小宽度，列间距 24 px。

### Power / 电源
- Wavi keeps the Mac from idle sleep while it runs, so the phone does not lose it (Settings · Automation · Power, on by default).
  Wavi 运行时阻止 Mac 空闲睡眠，手机不再因此断开（设置 · 自动化 · 电源，默认开）。

### Phone / 手机
- The phone has its own 设置 page (theme, what opens at launch, Live Activities, haptics, clearing the cache), and the context sheet is redrawn in system glass.
  手机有了自己的设置页（主题、启动时打开、灵动岛和锁屏卡片、触感反馈、清除缓存）；context sheet 改用系统玻璃重画。

## [0.22.0] - 2026-11-24

A near-black dark palette for 实色 and 实心玻璃, a GUI model menu grouped by family, and the phone's board, Markdown, context ring and 设置 groundwork.
实色和实心玻璃的深色换成近黑配色，GUI 模型菜单按系列分组；手机端的看板、Markdown、context 圆环也随这一版发出。

### Appearance / 外观
- The dark 实色 and 实心玻璃 palette is near-black with higher contrast, and the sidebar selection is flat on it.
  实色和实心玻璃的深色换成近黑高对比配色，侧栏选中项在其上画成平的。

### GUI sessions / GUI 会话
- The model menu lists model families first (with each family's latest model); hovering a family opens a column with its earlier versions, which follows list changes and keyboard focus.
  模型菜单先列模型系列（带各系列最新的模型），悬停系列后在新的一列里选更早的版本；这一列随列表变化和键盘焦点更新。

### Phone / 手机
- The phone has a 会话 | 看板 board with 进度 and GitHub, rendered Markdown with file chips, a finished turn folded into 「工作了 …」, and a context ring with its sheet.
  手机端有「会话 | 看板」，看板含进度和 GitHub；富文本 Markdown 和文件 chip；一轮完成后折成「工作了 …」；context 圆环和它的 sheet。

### Website and updates / 官网与更新
- The website loops its six agent diagrams and the board while in view; the sidebar says when the update check fails.
  官网的六个 agent 图和看板在可视时循环播放；更新检查失败时侧栏会说明。

## [0.21.0] - 2026-11-19

A full access level for every agent, deletable worktrees and a quieter interface: dispatched sessions follow their dispatcher's permission, the Worktree view deletes several worktrees at once, shortcut hints show on hover, and your messages fly from the composer into the chat.
每个 agent 都有「完全访问」，worktree 能删干净，界面更安静：派出的会话跟派活方的权限走，Worktree 视图能多选一起删，快捷键悬停才出现，你的消息从输入框飞进对话。

### Permissions / 权限
- GUI sessions have a fourth permission level after Auto, 完全访问, for every agent: Claude runs with bypassPermissions, Codex with approval never and no sandbox, and Wavi allows every request for Pi and ACP agents.
  GUI 会话在「自动」之后多了第四档「完全访问」，每个 agent 都有：Claude 用 bypassPermissions，Codex 不再询问且不用沙箱，Pi 和 ACP agent 由 Wavi 放行所有请求。
- Scheduled terminal sessions list the permission levels each CLI can be launched with.
  定时任务里的终端会话按各家 CLI 列出它能用的权限档。
- A dispatched session starts at its dispatcher's permission (full access when its agent has no Auto), and a leader session runs at Auto.
  派出的会话按派活方的权限启动（这家没有「自动」时用「完全访问」）；leader 会话默认「自动」。

### Worktrees
- Pick several worktrees with ⇧ / ⌘ click and delete them at once (⌫ or the right-click menu); the menu counts only what will really be deleted.
  ⇧ / ⌘ 点击多选 worktree，一起删除（⌫ 或右键菜单）；菜单里的数量是实际会删的个数。
- 可清理 holds only worktrees that can be deleted; a worktree whose only change is an untracked symlink (such as a broken `node_modules` link) can be deleted.
  「可清理」里只放真能删的；只多出一个未跟踪符号链接（比如断了的 `node_modules` 链接）的 worktree 可以删。
- Deleting one worktree whose only obstacle is uncommitted changes offers 丢弃并删除, listing the files that will be lost. Wavi's snapshot worktrees can be deleted and go with their session.
  逐个删除时，唯一的阻碍是未提交改动的 worktree 可以「丢弃并删除」，确认框列出会丢的文件。Wavi 的快照 worktree 能删，并随会话一起删掉。

### GUI sessions / GUI 会话
- A message you send flies from the composer to its place in the chat, on the desktop and the iPhone.
  你发出的消息从输入框飞到它在对话里的位置，桌面和 iPhone 都是。
- A long message of yours opens folded behind 展开 — 10 lines on the desktop, 8 on the iPhone.
  你的长消息默认折叠在「展开」后面：桌面 10 行，iPhone 8 行。
- Claude sessions take the agent's own title sooner, also after a short first turn.
  Claude 会话更早换成 agent 起的标题，第一轮很短时也一样。

### Interface / 界面
- Shortcut hints on the sidebar and on buttons show only on hover or keyboard focus; 设置 · 快捷键 lists every shortcut by area.
  侧栏和按钮上的快捷键只在悬停或键盘焦点时出现；设置 · 快捷键 按区域列出全部快捷键。
- 终端 and iOS 模拟器 move into the session header's … menu, leaving four view icons.
  「终端」和「iOS 模拟器」挪进会话头的「…」菜单，视图图标回到 4 个。
- Under 实心玻璃 the board's status cards get the glass edge — a top highlight and a hairline, no drop shadow.
  材质为「实心玻璃」时，看板的状态卡片也画玻璃边缘：顶部一道亮线和一圈发丝线，没有投影。
- The built-in browser no longer opens new ports by itself, and the page leaves together with the closing right panel.
  内置浏览器不再自动打开新端口；关闭右侧栏时网页和面板一起离开。

## [0.20.0] - 2026-11-17

A livelier GUI chat, a new icon set and a third window material: a message shows its run row the moment you send it, the chat links files, colors code and folds stacks, and every icon in Wavi and the iPhone app is now Hugeicons.
GUI 对话更有生气，换了一套图标，窗口多了一种材质：消息一发出就有运行行；对话里的文件可点、代码着色、错误栈折叠；Wavi 和 iPhone 上的图标全部换成 Hugeicons。

### GUI sessions / GUI 会话
- The agent's mark and a run row appear the moment you send: the step running now, or 思考中, with a rolling clock to 0.1 s; the iPhone shows the same row.
  发出消息的同一刻就出现 agent 头像和运行行：正在跑的那一步或「思考中」，用时滚动到 0.1 秒；iPhone 上也一样。
- What is still running is no longer a spinner: the row shows that step's icon (思考 is a brain) and light sweeps over its words from left to right.
  正在进行的事不再用转圈：行首是那一步的图标（思考是大脑），文字从左到右亮起。
- File references in replies and tool output are links (hover to see the line, click to open it in 文件); web search shows its results and page titles; code blocks and diffs are colored by language; test commands show passed and failed counts; library frames in a stack fold away.
  回复和工具输出里的文件引用可以点（悬停看那一行，单击在「文件」里打开）；网页搜索显示结果和网页标题；代码块和 diff 按语言着色；测试命令显示通过和失败数；错误栈里依赖库的帧折叠起来。
- ↓ 回到最新 appears when new output comes while you are scrolled up.
  往上翻着时来了新输出，出现「↓ 回到最新」。
- Claude sessions: rewind to before an earlier message (the chat, the code or both), and switch between an edited message's versions.
  Claude 会话：回退到某条消息之前（对话、代码或两者），改过的消息可以切换版本。

### Icons / 图标
- Every icon on the desktop and the iPhone is now Hugeicons (stroke, rounded), drawn from one glyph table.
  桌面和 iPhone 的图标全部换成 Hugeicons（线性圆角），出自同一张对照表。

### Appearance / 外观
- 设置 · 外观 · 窗口 · 材质 has a third choice, 实心玻璃: opaque like 实色, with a glass finish only at the edges of cards, menus, sheets, the selected state, primary buttons and fields.
  设置 · 外观 · 窗口 · 材质 多了第三项「实心玻璃」：和实色一样不透明，玻璃感只在卡片、菜单、sheet、选中状态、主按钮和输入框的边缘。
- Session terminals' right margin now matches the left.
  会话终端右边的留白和左边一样宽了。

### Usage / 额度
- After a plan usage reset, Wavi follows the lower figure within the same period instead of keeping the one from before the reset.
  额度重置后，Wavi 在同一周期里跟着降下来，不再停在重置前的数。

## [0.19.0] - 2026-11-16

Wavi in English, 看板 with a GitHub tab, and a leader for each project: the whole interface follows 设置 · 外观 · 语言; 总览 becomes 看板 with 进度 and GitHub; a leader session dispatches the work and never edits code. 0.18.0 was tagged but never published (notarization failed), so its right-panel 终端 and iOS 模拟器 ship here too.
Wavi 有英文了，看板加了 GitHub，每个项目可以有一个 leader：整个界面跟着 设置 · 外观 · 语言；总览改成看板，分「进度」和「GitHub」；leader 会话只派活、不改代码。0.18.0 打了 tag 但公证失败没有发布，它的右侧栏「终端」和「iOS 模拟器」也在这一版里。

### Language / 语言
- 设置 · 外观 · 语言: 跟随系统, 中文 or English; every desktop text, the macOS permission prompts and the prompts Wavi writes for agents follow it, switching without a restart. The iPhone app follows the language you set for it in iOS.
  设置 · 外观 · 语言：跟随系统、中文或 English；桌面上所有文字、macOS 权限弹窗、Wavi 写给 agent 的提示都跟着它，切换不用重启。iPhone 跟随 iOS 里给 Wavi 设的语言。

### 看板 (was 总览)
- 总览 is now 看板: 进度 groups every session by status as a board (the list view is gone), and a GitHub tab lists issues and PRs for each project, one click from an agent.
  「总览」改名「看板」：「进度」按状态把所有会话排成看板（列表视图去掉），「GitHub」页签列出每个项目的 issue 和 PR，点一下交给 agent。
- A GUI session's overlay shows its chat, which you can answer there, instead of an empty terminal; a terminal's overlay keeps its own background to the edge.
  GUI 会话的浮层显示它的对话，可以直接回复，不再是一块空终端；终端浮层的底色铺满到边。

### Leader sessions / Leader 会话
- With 设置 · 自动化 · leader 会话 on, a project can have one leader (Claude Code or Codex in a terminal): it only dispatches (Codex starts read-only), asks you with `wavi tell`, and after one confirmation takes over sessions you opened (`wavi adopt`).
  打开 设置 · 自动化 · leader 会话 后，每个项目可以有一个 leader（终端里的 Claude Code 或 Codex）：只派活（Codex 以只读启动），用 `wavi tell` 问你，经你确认一次后接管你开的会话（`wavi adopt`）。
- The dispatch tree bends into each child and shows what waits for 开始; Claude agent teams draw as lanes under the lead's terminal.
  派活树用弯线连到每个子会话，等你点「开始」的先挂在下面；Claude agent team 画成 lead 终端下面的泳道。

### Sidebar / 侧栏
- ⇧ / ⌘ click picks several sessions; right-click 关闭 N 个会话 or ⌫ closes them after one confirmation (issue #6).
  ⇧ / ⌘ 点击多选会话，右键「关闭 N 个会话」或按 ⌫，确认一次后一起关掉（issue #6）。
- 定时任务 sits under 看板; 额度 is back at the bottom above 设置.
  「定时任务」挪到「看板」下面，「额度」回到底部「设置」上面。

### Git / 合入
- The exit zone is three nodes with one main button at a time: 提交 → 合并 (a local squash) or 创建 PR → 推送 → 归档; the review runs only before a push, on what the remote does not have yet.
  出口区改成三个节点，一次只亮一个主按钮：提交 → 合并（本地 squash）或 创建 PR → 推送 → 归档；审阅只在推送前做，只看远程还没有的提交。
- 让 <agent> 处理 a PR comment: the agent fixes it, pushes, replies on the thread and resolves it; issues handed to an agent close through `Closes #N`.
  PR 评论「让 <agent> 处理」：agent 改完、推送、在 thread 下回复并 resolve；交给 agent 的 issue 靠 `Closes #N` 关闭。

### GUI sessions / GUI 会话
- 模式, 快速 and Ultracode share one composer button; the composer's fill follows the see-through chat card; avatars are as tall as a one-line bubble.
  模式、快速、Ultracode 合成输入框里的一个按钮；输入框底色跟着半透明的对话卡片；头像和单行气泡一样高。

### Appearance / 外观
- 设置 · 外观 · 背景图片: a picture of your own under the whole window; one base layer over the window, cut out at each card; two opacities only, CLI and GUI, 20–100%, 85% by default.
  设置 · 外观 · 背景图片：整窗最底层铺你自己的图；整个窗口一层底，在每张卡片处挖空；透明度只有 CLI 和 GUI 两项，20–100%，默认 85%。
- Session strips sit in their own pane under the card; 文件 rows show their file type's icon; the Worktree view is one line per worktree.
  会话下方的卡片放进各自的 pane；「文件」每行显示文件类型图标；Worktree 视图每个 worktree 一行。

### Right panel (from 0.18.0) / 右侧栏（0.18.0 的内容）
- 终端 view: shells in the session's worktree, one tab each; iOS 模拟器 view: tap, scroll and type into a simulator without leaving Wavi.
  「终端」视图：会话 worktree 里的 shell，一个 tab 一个；「iOS 模拟器」视图：不离开 Wavi 就能点按、滚动、打字。

### Usage / 额度
- 设置 · 额度's stats drop the rules between the numbers and the empty frames before your first log; the bar chart keeps only its top rule and baseline.
  设置 · 额度 的统计去掉数字之间的竖线和第一条记录之前的空月份；柱状图只留顶线和基线。

## [0.18.0] - 2026-11-13

A terminal and an iOS simulator in the right panel: shells in the session's worktree, and a simulator you tap, scroll and type into without leaving Wavi.
右侧栏加终端和 iOS 模拟器：在会话所在的 worktree 里开 shell，不离开 Wavi 就能点按、滚动、打字操作模拟器。

### Right panel / 右侧栏
- 终端 view: plain shells in the current session's worktree, one tab each, shared by that worktree's sessions; tabs come back after a reload or restart, and archiving a worktree ends its shells.
  「终端」视图：当前会话所在 worktree 里的普通 shell，一个 tab 一个，同一个 worktree 的会话共用；重载、重启后 tab 接回，归档 worktree 时结束它的 shell。
- iOS 模拟器 view: one simulator for the whole app, streamed and driven through serve-sim on 127.0.0.1; tap, drag, scroll, type, Home, rotate, pick or boot a device; the helper stops 60 s after the panel closes and when Wavi quits.
  「iOS 模拟器」视图：全局一台，经 127.0.0.1 上的 serve-sim 显示画面和接收输入；点按、拖动、滚动、打字、主屏幕、旋转、选设备和启动设备；关面板 60 s 后和退出 Wavi 时停掉 helper。
- The session header has six view icons; at the default 480 width the usage meter folds away and comes back past 524.
  会话头的视图图标变成 6 个；默认 480 宽时额度收起，拖宽超过 524 才出现。

## [0.17.0] - 2026-11-12

Ultracode and a merge chain that says what comes next: turn Ultracode on yourself and watch each workflow run in the chat and the sidebar; Git · 变更 says where a worktree is stuck and what the next step is. Windows get one 玻璃 material, cards sit 6 px in from the window's edges, and pictures you send stay on your message.
Ultracode 和会说下一步的合入链路：Ultracode 由你自己打开，每次 workflow 运行画在对话和侧栏里；Git · 变更 写出 worktree 卡在哪、下一步是什么。窗口材质合成一种「玻璃」，卡片离窗口边留 6 px，发出的图片留在你的消息上。

### GUI sessions / GUI 会话
- An Ultracode switch beside 快速 in the composer, for this session only and never turned on by Wavi; Workflow calls draw as run cards (confirm, phase progress, tokens, stop, how it ended), and running workflows show as rows under their session in the sidebar.
  输入框「快速」右边的 Ultracode 开关，只对这个会话，Wavi 从不替你打开；Workflow 调用画成运行卡（确认、phase 进度、token、停止、结束状态），运行中的 workflow 在侧栏会话下面一行一行列出。
- Pictures you send show as 64 px thumbnails above your bubble, and stay after a restart or a resumed session (Claude, Codex, Pi, ACP agents).
  你发出的图片是气泡上方 64 px 的缩略图，重开 app、续上会话后照样在（Claude、Codex、Pi、ACP agent）。
- The skill text Claude adds after a Skill call no longer shows as your message.
  Skill 调用后 Claude 补进来的 skill 正文不再显示成你的消息。

### Git / 合入
- Git · 变更 has a status line that says where the worktree is stuck, a main button that is the next step, and a ⋯ menu with every action and why one is blocked; 提交… with ticked files, 同步 / 拉取 / 推送 / 继续 / 中止 in the app, git and gh failures in plain words with one next step.
  Git · 变更 的状态行写卡在哪，主按钮就是下一步，⋯ 菜单列全部操作和挡住的原因；勾选文件的「提交…」，应用里的 同步 / 拉取 / 推送 / 继续 / 中止，git 和 gh 的失败用一句话说明并给一个下一步。
- Mark files 已看 in the change list (`已看 N / M`, a 未看 filter); ⌘K has a Git group; the built-in review takes in what you asked for in the session.
  变更列表按文件标「已看」（`已看 N / M`、「未看」筛选）；⌘K 加 Git 组；内置审阅带上你在会话里提的要求。

### Agents / Agent
- ⌘O on a project with no session starts the agent you used last (then the first CLI on PATH), not always Claude Code; batch 发送消息… and 停止 in 总览 reach every CLI agent.
  ⌘O 打开还没有会话的项目时启动最近用过的 agent（没有就用 PATH 上的第一家），不再固定是 Claude Code；总览的批量「发送消息…」「停止」对每一家 CLI agent 生效。

### Appearance / 外观
- 窗口 · 材质 is 玻璃 or 实色, with one 窗口底层不透明度 (30 % by default); the opacity you set for the material you saw carries over, including before macOS 26, where the window showed 磨砂玻璃.
  窗口 · 材质 只有「玻璃」和「实色」，窗口底层不透明度只有一个值（默认 30%）；你看到的那种材质的不透明度自动迁移，macOS 26 以前（窗口显示的是磨砂玻璃）也一样。
- Cards sit 6 px in from the window's top, right and bottom edges with 10 px corners; the traffic lights and the sidebar's top row move down to match.
  卡片离窗口的上、右、下边各留 6 px，圆角统一 10；红绿灯和侧栏顶行跟着下移。
- Chevrons beside CJK text in tool summaries, thinking and subagent rows line up; the terminal card clips instead of scrolling under its header.
  工具摘要、思考行和子 agent 行的箭头和中文对齐；终端卡片改为裁切，不再滚到 header 下面。

### Settings / 设置
- 设置 · 额度's heatmap drops the per-agent start lines and labels; each agent's start date stays in the legend.
  设置 · 额度 的热力图去掉各 agent 的起始竖线和标签，起始日仍写在图例里。

### Fixes / 修复
- Git view and background-review IPC act only on workspace folders; failures that used to change what you see silently (auto-fix, creating a worktree) are logged or said.
  Git 视图和后台审阅的 IPC 只接受 workspace 目录；以前静默改变界面的失败（自动修复、建 worktree）现在记日志或直接说明。

## [0.16.0] - 2026-11-10

Scheduled tasks, dispatch you can see, and token statistics: tasks that open a session or message one on a schedule, even with Wavi closed; a GUI dispatcher's chat draws its `wavi run` children as a fan-out graph, and runs of tool calls fold into one row; 设置 · 额度 counts tokens by week, month and year from the agents' own logs.
定时任务、看得见的派活和 token 统计：按时间开新会话或给已有会话发消息，Wavi 关着也行；GUI 派活方的对话把 `wavi run` 的子会话画成扇出图，连续的工具调用收成一行；设置 · 额度 从各家自己的日志按周 / 月 / 年统计 token。

### Scheduled tasks / 定时任务
- 定时任务 at the bottom of the sidebar (⇧⌘T): open a new session in a new worktree, or message an existing one when it is idle; every N minutes, daily, weekdays, weekly or once, with an end date; a missed run catches up once.
  侧栏底部「定时任务」（⇧⌘T）：开新会话（新 worktree）或在已有会话空闲时发消息；间隔、每天、工作日、每周或一次，可设截止日；错过的只补最近一次。

### GUI sessions / GUI 会话
- A dispatcher's `wavi run` calls draw as a fan-out graph, a strip above the composer tracks the children, and their reports are report cards instead of your bubbles.
  派活方 `wavi run` 的调用画成扇出图，输入框上方的派活条跟着子会话，派活报告是报告卡、不再是你的气泡。
- `wavi run` children open as GUI sessions when the dispatcher is one and the agent can (`--ui gui|cli` to choose).
  派活方是 GUI、子会话的 agent 能跑 GUI 时，`wavi run` 的子会话开成 GUI（`--ui gui|cli` 指定）。
- The context ring has numbers in GUI sessions: Claude, Codex, ACP agents and Pi each report context window use; it stays right across gateways, /compact and edits.
  GUI 会话的 context 圆环有数了：Claude、Codex、ACP 和 Pi 各自报 context 用量，换网关、/compact 和编辑后也对。
- Two or more tool calls between the agent's words fold into one summary row ("Read 2 files, ran 1 command ›") that opens to them; the agent's text, subagents, dispatch graphs and calls waiting for you stay out.
  agent 两段文字之间的两个以上工具调用收成一行摘要（「读取了 2 个文件，运行了 1 条命令 ›」），点开看每一行；agent 的文字、子 agent、派活图、等你确认的调用不收。

### Browser / 浏览器
- A new listening port in the current worktree opens in the right panel's browser (once per session and port; reloads when a restarted server comes back); 设置 · Worktree can turn it off.
  当前 worktree 出现新的监听端口时，右侧栏的浏览器自动打开它（同一会话同一端口一次；服务重启后回来会刷新）；设置 · Worktree 可关。

### Settings / 设置
- 设置 · 额度 adds token statistics: tokens, API-equivalent cost, sessions and streaks by week / month / year / all, daily or monthly bars, a year heatmap, and shares by agent, model, project and hour — read from Claude, Codex, OpenCode, Pi and Grok logs on this Mac, nothing stored by Wavi.
  设置 · 额度 加 token 统计：周 / 月 / 年 / 全部的 token、API 等价、会话、连续天数，每天或每月的柱、过去一年的热力图、按 agent / 模型 / 项目 / 小时的份额；只读本机 Claude、Codex、OpenCode、Pi、Grok 的日志，Wavi 不另存。

### iPhone / 手机
- Sessions created on the phone are GUI sessions when the agent has one: pick the model when creating, change effort and 模式 by button; opening a session on the phone marks it seen.
  手机新建的会话在 agent 有 GUI 时一律是 GUI 会话：新建时选模型，用按钮换思考程度和模式；手机打开过的会话算「看过」。

## [0.15.1] - 2026-11-08

GUI sessions, round two: a quieter chat with tool rows that read as icon · verb · target, a Paseo-style composer where you pick the agent and project before the first message, subagents and task lists in place, and Pi driven directly over `pi --mode rpc`. Settings split 外观 into 外观 / 终端 / 对话.
GUI 会话第二轮：对话更安静，工具行读作「图标 · 动词 · 目标」；输入框按 Paseo 重排，发第一条消息前能换 agent 和项目；子 agent 和任务清单在原处显示；Pi 直接走 `pi --mode rpc`。设置里的外观拆成 外观 / 终端 / 对话。

### GUI sessions / GUI 会话
- A chat type scale tied to 对话 · 字号; the message column lines up with the composer; Markdown draws no lines under headings, for `---` or between table rows.
  对话字号体系跟随「对话 · 字号」，消息列和输入框对齐；Markdown 标题、`---` 和表格行之间不再画线。
- Tool rows read as icon · verb · target; a command keeps its full text, exit code and output colors; edits to several files show one diff per file; a permission to edit a file shows its diff.
  工具行读作「图标 · 动词 · 目标」；命令保留整条命令、退出码和输出颜色；一次改多个文件时每个文件一块 diff；改文件的确认卡片显示 diff。
- Subagents unfold under their own row; the current task list sits above the composer; the / menu splits 命令 and Skills; slash commands show as your own messages; background task notices are no longer your bubbles.
  子 agent 在自己那一行下展开；当前任务清单显示在输入框上方；「/」菜单分「命令」和「Skills」；斜杠命令显示成你发的消息；后台任务的通知不再显示成你的气泡。
- The composer follows Figma 65: one box with + · model · 模式 · 快速 underneath; before the first message you can switch agent and project, and the agent menu lists every installed agent's models without opening a conversation there. 计划 joins 模式; 快速 for Claude and Codex.
  输入框按 Figma 65：一个框，下面一行「+」· 模型 · 模式 · 快速；发第一条消息前能换 agent 和项目，agent 菜单不开对话就能列出每家装了的 agent 的模型。「计划」并进模式；Claude 和 Codex 有「快速」。
- Session titles come from the agent for Claude (also after a slash command), Codex and ACP agents; Pi runs over `pi --mode rpc` instead of pi-acp.
  会话标题取 agent 自己的名字：Claude（斜杠命令开头也有）、Codex 和 ACP agent；Pi 改用 `pi --mode rpc`，不再要 pi-acp。
- Fixes: Codex and ACP turns that fail say why, Codex history keeps exit codes and MCP results, replayed ACP messages are one bubble, tool output without escape codes, the chat card takes its placement's corners.
  修复：Codex 和 ACP 一轮失败时写出原因，Codex 历史保留退出码和 MCP 结果，ACP 回放的消息是一个气泡，工具输出不带转义码，对话卡片的圆角跟随位置。

### Settings / 设置
- 外观 splits into 外观 (theme, window, full-screen background), 终端 (colors, font, accessibility) and 对话 (avatars, font, layout); under 实色 the terminal and chat cards are solid too.
  外观拆成三页：外观（主题、窗口、全屏背景）、终端（配色、字体、辅助功能）、对话（头像、字体、版面）；「实色」时终端和对话卡片也不透明。

## [0.15.0] - 2026-11-07

The iPhone app, redesigned: it says why it cannot reach the Mac, folds tool calls, shows avatars and tables, and changes a session's model, effort and permission for that session only. On the Mac: a solid window material, work under way survives a reload, and auto-fix for every agent that reports its turn.
iPhone App 重新设计：连不上 Mac 时说清原因，工具调用合成一句，有头像和表格，能只为这个会话改模型、思考程度和权限。Mac 上：窗口材质加回「实色」，重新加载窗口不丢进行中的事，所有能报告「这一轮结束」的 agent 都能自动修复。

### iPhone / 手机
- A new design system (black and white, Dynamic Type, Reduce Transparency and Reduce Motion) and every screen and state redrawn: pairing, the session list, the conversation, permissions and questions, Git · 变更 and its exits, new sessions.
  新的设计体系（黑白、跟随 Dynamic Type、降低透明度、减弱动态效果），配对、会话列表、对话、权限和提问、Git · 变更和出口、新建会话的所有画面和状态重画。
- When the Mac cannot be reached the phone says why: the Mac is asleep, Wavi is not open, Tailscale is off on the phone, no network, or one side needs an update; the last list stays, dimmed.
  连不上 Mac 时写清原因：Mac 睡眠、Wavi 没打开、手机的 Tailscale 没开、没网，或哪一端需要更新；上次的列表留着并置灰。
- The conversation folds consecutive tool calls into one line, ends a turn that changed files with its totals, leaves a line where a prompt was answered, shows avatars on both sides (yours chosen on the phone) and renders Markdown tables.
  对话里连续的工具调用合成一句，改了文件的一轮末尾有改动汇总，回答过的权限和提问留一行回执，两边有头像（自己的在手机上选），Markdown 表格正常显示。
- 会话设置: the model, effort and permission of one session, from the phone — every agent in a GUI session, Claude in a terminal session (its own pickers, kept to that session); never the agent's defaults.
  会话设置：在手机上改一个会话的模型、思考程度和权限——GUI 会话里所有 agent，终端会话里的 Claude（用它自己的选择框，只改这个会话），从不改 agent 的默认设置。
- The Live Activity adds a line for what else waits or runs, and says 已过期 when the phone stopped updating it.
  Live Activity 加一行「另有 N 个等你处理 · N 个运行中」，手机停止更新后显示「已过期」。

### Mac
- 实色 window material: an opaque window with a softer palette in dark and light.
  窗口材质加回「实色」：不透明的窗口，深浅两色都压低对比。
- Reloading the window keeps what is under way (exits, fixes, runs); auto-fix works for every agent that reports the end of its turn.
  重新加载窗口不丢进行中的事（出口、修复、运行）；自动修复交给每一个能报告「这一轮结束」的 agent。
- 在此新建会话 lists every agent; thinking rows appear only with text and 思考中 pulses; a PTY daemon that can no longer start a terminal is retired instead of adopted.
  「在此新建会话」列出全部 agent；思考行只在有文字时出现，「思考中」闪烁；不能再新建终端的 PTY 守护进程被淘汰，不再接管。
- Fixes from an architecture review: GUI 总是允许 no longer writes ~/.claude/settings.json, restarted terminals take input after reattach, one way to run git, dependency rules checked in `npm run check`.
  架构审阅的修复：GUI 的「总是允许」不再写 ~/.claude/settings.json，重新接上后重启的终端能输入，git 只有一种调用方式，依赖规则进了 `npm run check`。

## [0.14.0] - 2026-11-05

GUI sessions: any agent as a chat instead of a terminal, with one set of pickers for every agent. Plus status grouping in the sidebar, cards that reach the window edges, and agents that use the system proxy.
GUI 会话：任何 agent 都可以用聊天界面代替终端，所有 agent 用同一套选择器。另外：侧栏按状态分组、卡片贴到窗口边缘、agent 走系统代理。

### GUI sessions / GUI 会话
- New sessions can be GUI instead of CLI (chosen at creation): Claude through `claude -p` stream-json, Codex through `codex app-server`, 15 more agents (Gemini, Qwen, OpenCode, Copilot, Cursor, Grok, Kimi, Droid, Amp, Kiro, Goose, Cline, Auggie, CodeBuddy, Pi) through ACP; Crush and Antigravity stay CLI only.
  新建会话可以选 GUI（创建时定，之后不切换）：Claude 走 `claude -p` stream-json，Codex 走 `codex app-server`，另外 15 家 agent 走 ACP；Crush 和 Antigravity 只能用 CLI。
- A chat with avatars and Markdown, tool rows with diffs, permission / question / plan cards, queued messages, a `/` command menu, image thumbnails and a composer with lists, quotes, code blocks and marks.
  像聊天：头像、Markdown、带 diff 的工具行、权限 / 提问 / 计划卡片、排队的消息、`/` 命令菜单、图片缩略图，输入框支持列表、引用、代码块和粗斜体。
- The composer is one line (+ · text · send); under it 格式, model · reasoning effort, 权限 (询问 / 接受编辑 / 自动), a 计划 switch and a context ring that shows context and the agent's plan usage. Every agent lists only what it supports; the choice is kept across restarts.
  输入框只有一行（+ · 文字 · 发送）；下面一行是格式、模型 · 推理强度、权限（询问 / 接受编辑 / 自动）、计划开关和 context 圆环（点开看 context 和当前 agent 的额度）。每个 agent 只列它支持的；选择跨重启保留。
- Copy a message, a code block or a tool's output; edit an earlier message of a Claude session and ask again from there.
  复制消息、代码块、工具输出；Claude 会话可以改之前的消息，从那里重新问。
- 设置 · 外观 · 对话: your picture, chat width, font, weight and size; window material and opacity.
  设置 · 外观 · 对话：我的头像、对话宽度、字体、字重、字号；窗口材质和不透明度。

### Sidebar and layout / 侧栏和布局
- The sidebar can group sessions by status (等你处理 first) as well as by project; Claude's own subagents show under their session.
  侧栏可以按状态分组（等你处理在最上面），也可以按项目；Claude 自己的子 agent 显示在它的会话下面。
- Cards reach the window's top, right and bottom edges; the session header is the card's top row and output scrolling under it blurs.
  卡片贴到窗口的上、右、下边；会话头是卡片的第一行，滚到它下面的输出渐进模糊。

### Agents / Agent
- Any agent dispatches work to others through a `wavi` command (F21).
  任何一家 agent 都能用 `wavi` 命令派活（F21）。
- Terminals and agents use the macOS system proxy when the app has no proxy variables of its own, so agents such as Grok reach their servers like the browser does.
  App 环境里没有代理变量时，终端和 agent 使用 macOS 系统代理，Grok 等 agent 能和浏览器一样连上自己的服务器。
- Phone remote control, Mac side (F22): pair an iPhone in 设置 · 手机.
  手机远程控制的 Mac 端（F22）：在设置 · 手机里配对 iPhone。


## [0.13.0] - 2026-10-31

Quieter type and motion that starts the moment you ask: menus grow out of what opened them, and reduced motion keeps its fades.
文字更安静，动效一按就动：菜单从打开它的地方长出来，「减少动态效果」时保留淡入。

### Look / 外观
- Tertiary text on dark is brighter (#808080, 5.0:1); titles are Medium; sidebar and settings navigation rows are 32 px.
  深色下的三级字提亮（#808080，对比度 5.0:1）；标题改为 Medium；侧栏和设置的导航行 32 px 高。
- In 设置 · 智能体, 复制安装命令 is secondary text and no longer competes with the agent names.
  设置 · 智能体 里的「复制安装命令」改为二级字，不再和 agent 名字抢。

### Motion / 动效
- Menus and the session header's popovers grow out of the button that opened them (150 ms); a submenu appears at once instead of replaying as you move across rows.
  菜单和会话头的弹出层从打开它的按钮长出来（150 ms）；子菜单直接出现，不再每换一行重放。
- A stronger ease-out everywhere: menus, toggles and closing drawers start moving immediately.
  缓出曲线更利落：菜单、开关、侧栏关闭一开始就动。
- 设置 comes up in 200 ms; icon buttons give way slightly when pressed; all spinners turn at one speed.
  设置弹窗 200 ms 入场；图标按钮按下时微微缩小；所有转圈同一速度。
- With 减少动态效果, fades and colour changes stay and only movement goes; opening or closing a drawer refits terminals at once.
  开启「减少动态效果」时只去掉位移，淡入和颜色变化保留；开关侧栏时终端立即重排。

## [0.12.3] - 2026-10-30

Fixes after v0.12.0: the main checkout's branch in the sidebar, no second merge after a squash, and terminals without a coloured ring.
v0.12.0 之后的修复：侧栏显示主目录的分支，squash 合并后不再提供第二次合并，终端四周不再有一圈别的颜色。
v0.12.1 and v0.12.2 were tagged but never built (a macOS 14 runner brownout, then stapling failing on the macOS 15 runner); their changes ship in this release.
v0.12.1 和 v0.12.2 打了 tag 但没有构建出来（先是 macOS 14 runner 计划停机，然后 macOS 15 runner 上 staple 失败），它们的改动都在这个版本里。

### Sidebar / 侧栏
- Sessions in the main checkout show their branch again, in the sidebar and in the session header, and follow `git switch`.
  主目录里的会话重新显示分支（侧栏和会话头），`git switch` 后跟着变。

### Git / 合并
- After 合并到 main 并推送 with a squash, the branch counts as merged: the footer offers no exits and main refuses a second merge, instead of pushing an empty commit.
  squash 方式「合并到 main 并推送」之后，分支算作已合并：底部不再给出口，main 拒绝第二次合并，不会再推一个空提交。
- After a squash the worktree's branch moves onto the squash commit, so the graph and clean-up see it as merged; a branch already pushed stays where it is.
  squash 之后 worktree 的分支移到 squash 提交上，图谱和清理按已合并处理；已经推送过的分支不动。
- Wavi reads which merge methods the repository allows; a rebase is no longer blocked by untracked files.
  Wavi 读取仓库允许的合并方式；rebase 不再被未跟踪文件挡住。
- Ref pills on a narrow graph drop out whole instead of all shrinking to their icons.
  图谱变窄时，ref 标签整个隐藏，不再全部缩成半个图标。

### Look / 外观
- A CLI that paints its own background (Grok) no longer sits in a ring of the theme's colour, and the native scrollbar strip is gone with "Show scroll bars: Always".
  自己画背景的 CLI（Grok）四周不再有一圈主题色；系统设成「始终显示滚动条」时也不再有原生滚动条那一条。
- Full screen: all text on the light field is readable; the title strip is 36 px and cards line up with 设置.
  全屏时光场上的文字都看得清；标题栏改为 36 px，卡片底边和「设置」对齐。

### Performance / 性能
- The exit preflight runs fewer `gh` and `git` calls.
  出口预检少跑 `gh` 和 `git`。

## [0.12.0] - 2026-10-29

Liquid Glass on macOS 26, a sidebar that reads on one line, and dispatch that asks under its own terminal.
macOS 26 上用系统的 Liquid Glass，侧栏每行从同一条线读起，派活确认挂在派活会话自己的终端下面。

### Sidebar / 侧栏
- Session rows are rearranged: the status glyph hangs in the left column and every line starts on the same text line (title · time / what it is doing / branch · agent mark). Each status has its own shape (a turning arc, a check, a warning triangle, a ring, a dash), and agent marks are one colour.
  会话行重排：状态图形在左边一列，每一行文字都从同一条线起（标题 · 时间 / 在做什么 / 分支 · agent 标志）。每种状态一个形状（转动的弧、对勾、警告三角、圆环、短横），agent 标志改为单色。
- The selection is a glass drop that flows between rows. With split panes, each pane's session gets one: a new pane's drips in, a closed pane's evaporates.
  选中会话是一块在行间流动的玻璃水滴。分屏时每一格的会话下各有一块：新开一格滴下来，关掉一格收缩消失。
- 更新 at the bottom of the sidebar shows the running version and 检查更新; settings no longer has a 关于 page.
  侧栏底部新增「更新」，显示当前版本并可检查更新；设置去掉「关于」页。

### Look / 外观
- On macOS 26 the window shell is the system's Liquid Glass; earlier macOS keeps the frosted shell.
  macOS 26 上窗口外壳换成系统的 Liquid Glass；更早的系统保持原来的毛玻璃。
- In full screen a light field is drawn behind the glass; choose one of 10 palettes or 自动 in 设置 · 外观 · 全屏背景.
  全屏时玻璃后面画一层光场，在设置 · 外观 · 全屏背景里选 10 种配色之一或「自动」。
- A boot screen from the first frame: dots gather into the mark, and the welcome page carries it into place.
  启动画面：第一帧就有内容，细点聚成标志，欢迎页接过标志滑到位。
- 设置 · 智能体 and 设置 · 额度 show each agent's mark on the left edge.
  设置 · 智能体 和 设置 · 额度 在左边线上显示每家 agent 的标志。

### Dispatch / 派活
- An agent's request to start sessions waits in a strip under its own terminal instead of a sheet over the window. Its session shows 等你处理 and the other sessions stay usable; the started sessions are tied to it by a line in the sidebar.
  agent 请求开新会话时，确认条出现在它自己的终端下方，不再盖住整个窗口。这个会话显示「等你处理」，其他会话照常可用；开出来的会话在侧栏里用细线连到它。
- Esc in the agent withdraws the request. A request withdrawn while Wavi is still preparing it never starts sessions, with 自动开始 on as well.
  在 agent 里按 Esc 撤回请求。Wavi 还在准备时被撤回的请求不会开出会话，开着「自动开始」也一样。

### Performance / 性能
- Large hook payloads (a whole file read, long command output, a file written) are trimmed before they reach the app, so they no longer hold up every terminal's output.
  hook 里的大载荷（读入的整个文件、长命令输出、写入的文件内容）在送进应用前裁掉，不再拖住所有终端的输出。
- Terminal screens are saved and restored without blocking, the sidebar's glass drop no longer forces a layout on every status update, and startup no longer runs `sw_vers`.
  终端画面的保存和恢复不再阻塞，侧栏的水滴不再在每次状态更新时强制排版，启动时不再同步执行 `sw_vers`。
- Sessions no pane shows get far less output in flight, so typing in a shown session stays quick while hidden ones dump output (10 hidden sessions writing 32 MB each: input latency p95 from ~420 ms to ~60 ms).
  没有显示在任何格子里的会话，在途输出上限大幅降低：后台会话大量输出时，前台会话打字仍然及时（10 个隐藏会话各写 32 MB 时，输入延迟 p95 从约 420 ms 降到约 60 ms）。

## [0.11.0] - 2026-10-28

Every agent's plan usage on one page, and a calmer Git · 变更.
每个 agent 的套餐额度集中到一页，Git · 变更 更安静。

### Usage / 额度
- 额度 above 设置 in the sidebar (⇧⌘U) opens 设置 · 额度: every installed agent's plan usage, the fullest first, and why a vendor has no figures (signed out, API key login, no plan figures, CLI too old, read failed). The usage alert setting moved here.
  侧栏「设置」上方的「额度」（⇧⌘U）打开设置 · 额度：列出每个装了的 agent 的套餐额度，最紧的在前；没有数字时写原因（没登录、API key 登录、没有套餐额度、CLI 版本太旧、读取失败）。额度提醒的开关挪到这一页。
- Plan bars show the window's elapsed time as an underlayer instead of a tick, in the session header, the usage popover and the new page.
  额度条把这个窗口已过去的时间画成底层，不再用竖线，会话头、额度浮层和这一页一致。

### Merge and PR / 合并与 PR
- In Git · 变更, an open file's row stays pinned at the top while you scroll its diff, and one click folds it; the ⋯ menu adds 全部收起.
  Git · 变更 里，展开的文件滚动时文件行吸顶，点一下即可收起；⋯ 菜单新增「全部收起」。
- The review block and the merge area are realigned: findings on two lines with the first three shown, every merge row the same height, switches label-first with square corners. A review with no P0 / P1 lands with its most severe findings ticked.
  审阅块和出口区重新对齐：每条发现两行、先显示前三条，出口区每行等高，开关标签在前、方角。没有 P0 / P1 的审阅默认勾选最高一级的发现。

### Interface / 界面
- In-app menus no longer draw separators.
  应用内菜单去掉分隔线。
- A second click on the expanded worktree row collapses it.
  再点一次展开的 worktree 行会收起。
- Port tags and the browser's port bar no longer list the agent CLI's own local sockets.
  端口标签和浏览器端口栏不再列出 agent CLI 自己的本地端口。

### Terminal / 终端
- Typing Chinese with the cursor near the right edge no longer shifts the terminal sideways.
  光标靠近右边时输入中文，终端不再整体横向错位。

## [0.10.0] - 2026-10-27

Git · 变更 now carries a change from diff to main or a PR in one place: the agent in the session writes the text and fixes CI, Wavi commits, merges, pushes and keeps the brakes on.
Git · 变更 在一处把改动从 diff 带到 main 或 PR：会话里的 agent 写文字、修 CI，Wavi 负责提交、合并、推送，并替你踩刹车。

### Merge and PR / 合并与 PR
- Three checkpoints and two exits. Look at the diff, optionally have an agent review it, then 合并到 main 并推送 or 创建 PR. The commit message, PR title and body, and CI fixes are written by the agent in the session into files Wavi reads back; Wavi runs commit, merge, push and `gh`. ⇧⌘M runs the primary exit.
  三个检查点、两个出口：看 diff，可选让 agent 审阅，然后「合并到 main 并推送」或「创建 PR」。提交说明、PR 标题和正文、CI 修复都由会话里的 agent 写进文件，Wavi 读回来；提交、合并、推送和 `gh` 由 Wavi 执行。⇧⌘M 执行主出口。
- The review result sits at the top of Git · 变更: who reviewed how many files, the conclusion, one finding per line (tick to send, click to jump), and a `P1` tag on the diff line it points at. Re-review only looks at what changed since.
  审阅结果放在 Git · 变更 顶部：谁审了几个文件、结论、每条发现一行（勾选后发送，点击跳到 diff），对应的 diff 行上有 `P1` 小标。重审只看之后改了的部分。
- After 合并到 main 并推送, main's CI shows up in the same session. A failure goes back to that session's agent to fix, with brakes: a limited number of attempts, and a fix that deletes or skips tests or loosens checks is stopped.
  合并到 main 并推送后，main 的 CI 结果回到原会话。失败会交给这个会话的 agent 去修，并带刹车：次数有限，删测试、跳过测试或放宽检查的修复会被拦下。
- A feature branch checked out in the project's main folder can merge and open a PR. A worktree already merged no longer offers 合并到 main…, and the merge sheet only states the outcome when there is nothing to merge.
  项目主目录检出的功能分支也能合并和创建 PR。已经合并的 worktree 不再显示「合并到 main…」，没东西可合时合并面板只写结果。

### Terminal / 终端
- Translucent terminals are drawn with WebGL instead of the DOM renderer, and Chinese text stays on the cell grid at any opacity.
  半透明终端改用 WebGL 绘制，任何不透明度下中文都对齐网格。
- The glass ring around translucent terminals is filled, the last CJK glyph of a row is no longer clipped, and a terminal paints at once after it is shown or resized.
  半透明终端外圈的玻璃边填满了，行尾的中文不再被裁掉一半，终端显示或改变大小后立即重画。

### Appearance / 外观
- New logo: two interlocking loops on a warm off-white tile.
  新 logo：米白底上两条交织的环。
- With a narrow right panel, the context and usage above it hide instead of running into the view icons.
  右侧栏拖窄时，上方的 context 和额度会收起，不再压到视图图标上。

### Performance / 性能
- Only the sidebar row and terminal pane that changed are redrawn, and changes inside dependency or cache folders no longer trigger git rescans.
  只重画有变化的侧栏行和终端；依赖、缓存文件夹里的变化不再触发 git 重新扫描。

## [0.9.0] - 2026-10-26

The window is now glass, and the sidebar and right panel slide open with a spring.
窗口外壳改成了玻璃，侧栏和右侧栏打开、关闭时有弹簧动效。

### Appearance / 外观
- The window shell is fixed glass: native macOS vibrancy with one dark and one light tint. The sidebar, session headers and the right panel's title sit on the glass; terminals, the right panel's content, the overview and the welcome page are cards with rounded corners and a 6 px gap. Imported themes and the terminal background only change the terminal card. Split panes are separated by a glass gap instead of a thin line. The 侧栏毛玻璃 setting is gone.
  窗口外壳固定是玻璃：macOS 原生毛玻璃加深色、浅色各一层色调。侧栏、会话头、右侧栏标题在玻璃上；终端、右侧栏内容、总览和欢迎页是圆角卡片，间距 6。导入主题和终端底色只改终端那张卡片。分屏之间的细线改成一条玻璃缝。“侧栏毛玻璃”设置去掉了。
- The sidebar and right panel open and close with a spring, their content sliding in from its own side. The terminal resizes once, when the animation ends, so the agent's TUI sees one size change. No animation when 减少动态效果 is on in macOS.
  侧栏和右侧栏打开、关闭时按弹簧展开，内容从自己那一边滑进来。终端只在动画结束时重排一次，agent 的界面只收到一次尺寸变化。系统开了“减少动态效果”时没有动画。
- With the right panel open, the session's tools (context, usage, attachments, the four view icons, …) stay at the far right of the window above it instead of crowding the header. When the window is narrow, the right panel shrinks to 400 before it floats over the terminal.
  右侧栏打开时，会话的工具（context、额度、附件、四个视图图标、…）留在窗口最右、右侧栏上方，不再和会话头挤在一行。窗口不够宽时右侧栏先变窄到 400，放不下才浮在终端上。
- Menus and the session header's popovers share one floating style with rounded corners, a top highlight and a thin edge.
  菜单和会话头的弹出层统一成同一种浮层：圆角、顶部高光、细边。

## [0.8.1] - 2026-10-26

Stop macOS asking "Wavi would like to access your Desktop" when a session starts in your home folder.
会话从主目录开始时，不再反复弹出“Wavi 想访问桌面”。

### Fixed / 修复
- When a session's folder is your home directory (a plain terminal starts there) or contains Desktop, Documents or Downloads, the 文件 and Git views no longer watch it recursively, walk into those three folders, or resolve paths printed under them, so macOS has nothing to ask about. A project that lives inside Desktop is unaffected, and opening one of those folders yourself still lists it. A home directory that is itself a git repository is not covered yet.
  会话的文件夹是主目录（普通终端默认从这里开始）或包含桌面、文稿、下载时，文件和 Git 视图不再递归监视它、不再遍历这三个文件夹、也不再解析终端里打印的、落在其中的路径，macOS 就没有东西可问了。项目本身在桌面里不受影响，你自己点开某个文件夹仍然照常列出。主目录本身是 git 仓库的情况暂时没处理。

## [0.8.0] - 2026-10-25

Change the terminal's background, and import a Ghostty or iTerm theme.
终端底色可以改了，也能导入 Ghostty 和 iTerm 的主题。

### Appearance / 外观
- 设置 · 外观 · 窗口 has 终端底色 (跟随主题 / 自定义) and 底色值: click the swatch for the system color picker, or type or paste a hex. While the terminal follows the theme, the value is dimmed and shows the color in effect; the last custom color is remembered. The text and ANSI colors follow the background's lightness, so a light background under the dark theme still reads. Gradients and images are still not offered.
  设置 · 外观 · 窗口多了“终端底色”（跟随主题 / 自定义）和“底色值”：点色块打开系统取色器，也可以直接输入或粘贴十六进制。跟随主题时底色值置灰并显示当前实际的颜色，自定义过的颜色会记着。文字和 16 色按底色的明暗选，所以深色主题下用浅色底也看得清。仍然不提供渐变和图片背景。
- 导入主题… (under the theme swatches) reads a Ghostty theme file or an iTerm `.itermcolors` preset. Its background, foreground, cursor, selection and 16 ANSI colors are used as they are, so the terminal shows exactly the colors you imported. A file that is not a theme, or lacks a color, is refused with a reason and nothing changes. 恢复默认 clears the imported colors.
  主题色块下方的“导入主题…”读 Ghostty 主题文件或 iTerm 的 `.itermcolors`。它的背景、前景、光标、选区和 16 色原样用于终端，导入的是什么颜色，终端里看到的就是什么颜色。不是主题的文件、或缺少某个颜色的文件会被拒绝并说明原因，设置不变；“恢复默认”会清掉导入的颜色。

## [0.7.0] - 2026-10-25

Start 19 agent CLIs natively, put a PR together from one sheet, run the same task several ways, and read each session's agent and branch in the sidebar.
原生启动 19 家 agent CLI，一个面板完成提交、推送和 PR，同一个任务开几份比较，侧栏直接看到每个会话是哪家 agent、哪个分支。

### Agents / 智能体
- 新建会话 now picks from a menu of the CLIs installed on your Mac: Claude Code, Codex, OpenCode, Gemini CLI, Qwen Code, Pi, Copilot, Cursor, Grok, Kimi, Droid, Amp, Kiro, Crush, Goose, Cline, Antigravity, Auggie and CodeBuddy, or a plain terminal. Each starts in its worktree, can be resumed, and takes a first message.
  新建会话改为下拉菜单，列出本机装了的 CLI：Claude Code、Codex、OpenCode、Gemini CLI、Qwen Code、Pi、Copilot、Cursor、Grok、Kimi、Droid、Amp、Kiro、Crush、Goose、Cline、Antigravity、Auggie、CodeBuddy，或普通终端；每个都在自己的 worktree 里启动、能续上、能带首条消息。
- Status is exact where the CLI allows it (per-launch hooks for Gemini, Qwen and Pi; the terminal's program-status protocol for OpenCode, Grok, Crush, Goose and Pi 1.1+) and estimated from the title otherwise. 设置 · 智能体 lists each CLI with its version, whether its status is exact or estimated, and the install command for the ones you lack. Wavi never touches their global config.
  能准确的就准确（Gemini、Qwen、Pi 每次启动注入 hooks；OpenCode、Grok、Crush、Goose、Pi 1.1+ 走终端状态协议），其余看标题估计。设置 · 智能体列出每家的版本、状态是准确还是估计，以及没装的安装命令；不改它们的全局配置。
- The sidebar shows each session's agent with its own logo, and the worktree's branch, on the row's last line.
  侧栏每个会话的最后一行写这个会话跑的 agent（用它自己的图标）和 worktree 的分支。

### Same task, several ways / 同任务多解
- From a conversation, “同任务多解…” (⇧⌘N, also in the session menu, ⌘K and the terminal's right-click menu) opens 2–4 new worktrees off its branch, each with an agent you pick and the task you chose: the text you selected, the agent's plan, or what you said in that session. The session itself is not one of them.
  从对话里发起：“同任务多解…”（⇧⌘N，也在会话菜单、⌘K 和终端右键菜单里）在它的分支上开 2–4 个新 worktree，各跑你选的 agent，任务是你选中的文字、agent 的计划或你在这个会话里说过的话；原会话不算一份。
- When they have all stopped, the original session gets one report with every branch, diff size and check result, to compare and recommend; merging stays yours. If it cannot be delivered it waits under the terminal for 送进去.
  几份都停下后，原会话收到一份汇报（每份的分支、改动量和检查结果），用来比较和推荐，合并仍由你做；送不进去时留在终端下方等你点“送进去”。

### Pull requests / PR
- The PR button follows the worktree's git state (提交并创建 PR, 创建 PR, 提交并推送, 推送到 PR #N, 打开 PR #N). The sheet gains a 提交 section: tick files, edit the message, then commit, push and create run in order, each step with its progress and the git hook's output if it fails.
  PR 按钮按 worktree 的 git 状态换文字。面板多一段“提交”：勾文件、改提交说明，然后按提交、推送、创建的顺序做，每一步写明进度，失败时显示 git hook 的输出。
- AI 写 fills the commit message and PR text from your own Claude or Codex login (Haiku by default); you read it before using it. Model and “write on open” live in 设置 · 自动化 · PR, both off by default.
  “AI 写”用你本机 Claude 或 Codex 的登录写提交说明和 PR 标题正文，你看过再用；模型和“打开面板时自动写”在设置 · 自动化 · PR，默认关。

### Interface / 界面
- The context popover shows only the figure and its bar; the usage popover only each vendor's windows (name, %, reset, bar). Captions, the trend line, pace sentences and the per-session shares are gone.
  context 浮层只留数字和条，额度浮层只留每个厂商的窗口（名称、百分比、重置时间、条）；说明文字、趋势线、速度预测和各会话份额都去掉了。
- 设置 no longer draws dividers or outlines on rows, navigation, inputs and buttons.
  设置去掉了行、导航、输入框和按钮上的所有分隔线和描边。
- The README is English first, with real screenshots; the Chinese one is README.zh-CN.md.
  README 改为英文在前、配真实截图，中文在 README.zh-CN.md。

### Fixed / 修复
- Opening a file from a terminal link before the 文件 view had been shown left its tree empty; it now lists the root.
  先点终端里的文件路径、再打开文件视图时文件树是空的，现在会列出根目录。
- Where two split hairlines cross, the outer split's line is now the one you grab.
  分屏里两条分隔线交叉处，现在抓到的是外层那条。

## [0.6.0] - 2026-10-22

Let agents hand work to each other, and take a PR from review to merge without leaving Wavi.
让 agent 之间互相派活，并在 Wavi 里把 PR 从审阅一路做到合并。

### Dispatch / 派活与回报
- An agent can start new Claude Code or Codex sessions, each in its own worktree with its own task, in any direction (Claude to Codex, Codex to Claude, or the same kind), and gets their results back when they finish. Wavi gives every agent its tools at launch; nothing is written to your global agent config.
  agent 可以开新的 Claude Code 或 Codex 会话，每个都在自己的 worktree 里、带着自己的任务，方向不限（Claude 派给 Codex、Codex 派给 Claude、同一家互派），做完后结果自动回到派活的会话。工具在启动时注入，不写你的全局 agent 配置。
- Every batch waits for you: a panel says how many sessions, which agent, what task and who gets the results (设置 · 自动化 · 派活 can skip it). At most four open sessions per dispatcher, and dispatched sessions cannot dispatch further.
  每一批都先等你确认：面板写明开几个、什么 agent、发什么任务、结果报告给谁（设置 · 自动化 · 派活里可以免确认）。一个派活方同时最多 4 个，被派出的会话不能再往下派。
- Results reach the dispatcher through Claude's cross-session inbox or `codex queue`, never typed into its terminal; anything that cannot be delivered waits under it for 送进去. Dispatched sessions sit under their dispatcher in the sidebar, their header says 由「…」派出, and the overview lists them together.
  结果经 Claude 的跨会话收件箱或 `codex queue` 送到派活方，从不往它的终端里打字；送不进去的留在它下方等你点“送进去”。侧栏里子会话排在派活会话下面，会话头写“由「…」派出”，总览里把它们列在一起。

### Pull requests / PR
- 创建 PR opens a sheet with the title, a body from the repository's PR template or the commits, and this turn's checks and review as evidence; it can review before pushing.
  “创建 PR”打开面板：标题、按仓库 PR 模板或提交说明生成的正文，以及这一轮的检查和审阅作为证据；可以推送前先审阅。
- Unresolved PR threads and comments come back into Git · 变更 next to the lines they are about; tick them to send to the agent, mark them resolved, or post Wavi's review to the PR as a comment.
  PR 上没解决的讨论和评论回到 Git · 变更，挂在对应的行上；勾选后发给 agent、标记已解决，或把 Wavi 的审阅作为评论发到 PR。
- Merge a GitHub PR from the merge sheet: only the methods the repository allows, always pinned to the head you reviewed, with GitHub auto-merge, the merge queue or Wavi waiting for checks. Afterwards Wavi pulls the base and offers to archive the worktree.
  在合并面板里合并 GitHub PR：只列仓库允许的方式，总是锁定你审阅过的那个提交，可选 GitHub 自动合并、合并队列或由 Wavi 等检查通过。合并后拉取基线，并可归档 worktree。
- Two switches per PR, off by default: 自动修复 sends failing checks and new comments to the agent (at most 3 times), 通过后合并 merges once everything is green.
  每个 PR 两个开关，默认关：“自动修复”把失败的检查和新评论发给 agent（最多 3 次），“通过后合并”在全部通过后合并。

### Review / 审阅
- Review results are kept per worktree, so a restart does not review the same diff again, and findings you dismissed stay dismissed. Optionally the other vendor reviews (Codex reviews Claude's work and the other way round).
  审阅结果按 worktree 保存，重启后同一份 diff 不再重审，你忽略过的发现不再出现。可选由另一家来审（Codex 审 Claude 写的，反之亦然）。

### Fixed / 修复
- A branch whose upstream was `origin/main` could be pushed straight to main when creating a PR; it now always gets its own branch.
  上游指向 `origin/main` 的分支在创建 PR 时可能被直接推到 main；现在总是推到自己的分支。
- CI logs sent to the agent no longer carry escape codes, outdated threads can be resolved too, and the base catches up after GitHub merges a PR.
  发给 agent 的 CI 日志不再带转义字符，过时的讨论也能标记已解决，GitHub 合并 PR 后基线会跟上。

## [0.5.0] - 2026-10-21

Digest the work of many agents: what they checked, where they collide, one task to several agents, and a window per project.
消化多个 agent 的产出：跑过哪些检查、哪里会冲突、一个任务交给几个 agent，以及每个项目一个窗口。

### Review and merge / 审阅与合并
- The overview's 待审阅 rows and the merge sheet show which tests, lint and type checks the agent ran this turn and whether they passed (`测试 ✓ · lint ✗ · 类型 未跑`). Read locally from the agent's hooks, no tokens spent.
  总览的“待审阅”行和合并面板显示 agent 这一轮跑过哪些测试、lint、类型检查，以及是否通过（`测试 ✓ · lint ✗ · 类型 未跑`）。在本地从 hook 读出，不花 token。
- Conflict radar: in the background Wavi checks a repo's active worktrees against each other and against the base (`git merge-tree`, your worktrees are never touched) and marks 和 xxx 会冲突 / main 已前进 · 落后 N in the overview and the Worktree view; 让 agent rebase puts the steps into the agent's input line for you to send. Needs git 2.38 or later.
  冲突雷达：Wavi 在后台把同一仓库里活跃的 worktree 两两比对、并和基线比对（`git merge-tree`，不碰你的 worktree），在总览和 Worktree 视图标出“和 xxx 会冲突”“main 已前进 · 落后 N”；“让 agent rebase”把步骤放进 agent 的输入行，由你发送。需要 git 2.38 或更新。
- 一题多解: choose 多个 in the new-session sheet (⌘N), pick 2–4 Claude Code / Codex copies and write one task. Each copy gets its own worktree from the same base and the same task; compare them side by side in the overview, merge one, and archive the rest after you confirm.
  一题多解：在新建会话面板（⌘N）里选“多个”，定 2–4 份 Claude Code / Codex，写一段任务。每份在同一个基线上有自己的 worktree、收到同一段任务；在总览里并排比较，合并其中一份，确认后归档其余的。
- Batch actions in the overview: ⌘- or ⇧-click to select sessions, then send them the same message, stop or close them. Each asks first and lists what goes to whom.
  总览批量操作：按住 ⌘ 或 ⇧ 点击多选会话，然后发送同一条消息、停止或关闭。每样都先确认，并列出发什么、发给谁。

### Windows / 多窗口
- Drag a pane, or a session in the sidebar, out of the window to give it a window of its own; open a project in its own window from the project menu or with ⇧⌘O. Windows and their layouts come back after a restart, and closing a secondary window never stops an agent.
  把一格、或侧栏里的会话拖到窗口外，它就有了自己的窗口；在项目菜单或用 ⇧⌘O 把项目开在新窗口里。重启后窗口和布局都会恢复，关掉副窗口不会停掉 agent。

### Files / 文件
- The file preview wraps long lines and renders Markdown (a button shows the source); links open in the built-in browser or in the preview.
  文件预览的长行自动换行，Markdown 直接渲染（有按钮切回源码）；链接在内置浏览器或预览里打开。

### Fixed / 修复
- Status: two dialogs waiting at once no longer clear each other, subagents and background agents no longer start or end the main turn, and a wrong status corrects itself within seconds.
  状态：同时等着的两个对话框不再互相清掉；子 agent 和后台 agent 不再开始或结束主会话的这一轮；状态错了几秒内自己纠正。
- Typing no longer stalls with many sessions printing in the background: hidden terminals stopped redrawing every frame.
  很多会话在后台输出时打字不再卡顿：看不见的终端不再每帧整屏重画。
- When a tool stopped a process tree that Wavi was part of (for example a dev task stopped by another app), the background daemon ended every running agent. Now only a real logout or shutdown ends them.
  某个工具停掉包含 Wavi 的进程树时（例如另一个应用停掉了开发任务），后台守护进程会结束所有正在运行的 agent。现在只有真正的注销或关机才会结束它们。

## [0.4.0] - 2026-10-20

Keep several agents in view, and take their work all the way to a PR.
同时看住几个 agent，并把它们的改动一路送到 PR。

### Several sessions at once / 同时看几个会话
- Drag a session from the sidebar into the terminal area to show two to four sessions side by side. ⌘D / ⇧⌘D split, ⌥⌘ arrows move between panes, ⌥⌘W closes a pane; the layout comes back after a restart.
  从侧栏把会话拖进终端区域，最多 4 个并排。⌘D / ⇧⌘D 拆分，⌥⌘方向键在格之间移动，⌥⌘W 关掉一格；重启后布局还在。
- The overview board's overlay tiles up to four sessions: drag a window to swap or move it, drag the gaps and edges to resize.
  总览看板的浮层最多并排 4 个会话：拖窗口换位置，拖空隙和边缘调大小。

### Pull requests / PR
- With your own `gh` login, the sidebar and the overview show each session's PR and checks (`#123 ✓`). No OAuth, no stored token.
  用你自己的 `gh` 登录，侧栏和总览显示每个会话的 PR 和 checks（`#123 ✓`）。不做 OAuth，不存 token。
- 创建 PR pushes the branch and opens the PR; when checks fail, 让 agent 修复 puts the failure and the log tail into the agent's input line for you to send.
  “创建 PR”推送分支并开 PR；checks 失败时，“让 agent 修复”把失败项和日志末尾放进 agent 的输入行，由你发送。

### Files, images and plan limits / 文件、图片与额度
- Drag files or folders onto a session, paste a screenshot with ⌘V, or pick files with the paperclip: their paths go into the agent's input line.
  把文件或文件夹拖到会话上、⌘V 粘贴截图，或用回形针选文件：路径放进 agent 的输入行。
- When a session stops because the plan limit ran out, it shows when the limit resets and can send “继续” then, only if you ask it to.
  会话因套餐额度用完停下时，显示何时恢复；你点了才会在恢复后发送“继续”。
- Plan usage is asked from your Claude and Codex accounts directly, including per-model weekly limits; context is measured against the agent's own auto-compaction point.
  额度改为直接问你的 Claude 和 Codex 账号，含按模型的周额度；context 按 agent 自己的自动压缩点计算。
- Sessions on a third-party endpoint (CC Switch, Bedrock, Vertex, a non-OpenAI Codex provider) no longer show the official account's usage.
  走第三方端点的会话（CC Switch、Bedrock、Vertex、Codex 的非 OpenAI 服务商）不再显示官方账号的额度。

### Layout / 界面
- A rounded main surface, a sidebar you can drag wider (200–480, double-click to reset), and the right panel floating on the main surface. New orbit logo.
  主界面圆角，侧栏可拖宽（200–480，双击恢复），右侧栏浮在主界面上。新的轨道 logo。

### Fixed / 修复
- Chinese input: full-width punctuation stays full-width, no double-space period, Enter / Esc while composing no longer trigger app shortcuts; links and file paths end at Chinese text.
  中文输入：全角标点不再变半角、不再双空格变句号，组合输入中按 Enter / Esc 不再触发应用快捷键；链接和文件路径在中文处结束。
- Overlapping or wrong Chinese characters with many sessions on the WebGL renderer.
  多个会话下 WebGL 渲染中文叠字、错字。
- Agents kept running across ⌘Q no longer show as idle after a relaunch; a real ⌘F never opens find behind a dialog.
  ⌘Q 后重开，后台继续运行的 agent 不再显示为空闲；弹窗里按 ⌘F 不再在背后打开查找。
- Wavi never types into a menu that is open in the agent's TUI, and tells you when it held back.
  agent 界面里有菜单开着时，Wavi 不往里打字，并告诉你为什么没放进去。

### Changed / 变更
- Release builds are signed with a Developer ID and notarized by Apple: a downloaded Wavi opens without `xattr -cr`.
  发布版改用 Developer ID 签名并经 Apple 公证，下载后直接打开，不再需要 `xattr -cr`。

## [0.3.0] - 2026-10-19

Worktrees, review and a view over every agent. There is no separate 0.2.0: its work ships here.
Worktree、审阅和所有 agent 的总览。没有单独的 0.2.0，它的内容都在这一版里。

### Renamed to Wavi / 改名为 Wavi
- The app is now **Wavi** (bundle id `dev.wavi.app`). Your Terminal Reborn workspace and settings move over on the first launch.
  应用改名为 **Wavi**。旧的工作区和设置会在第一次启动时自动迁移。

### The terminal is the whole interface / 终端就是全部界面
- The input bar and the in-app answer bar are gone: you type straight into the agent's own TUI and answer its prompts there; Wavi only marks the session 等你处理.
  去掉输入栏和应用内作答条：直接在 agent 自己的界面里输入、作答，Wavi 只把会话标成“等你处理”。
- Terminal: ⌘F search, ⌘A / ⌘C / ⌘V with Chinese text, ⌥-drag to select while an agent captures the mouse, screen-reader mode, colors that follow the light / dark theme.
  终端：⌘F 搜索、⌘A / ⌘C / ⌘V（含中文）、agent 开启鼠标上报时按住 ⌥ 拖动选中、读屏模式、底色跟随浅色 / 深色。

### Agents keep running / agent 持续运行
- Quitting with ⌘Q leaves agents running; the next launch reattaches to the same processes and catches up on what happened meanwhile. ⌥⌘Q quits and ends them.
  ⌘Q 退出后 agent 继续运行，下次打开接回同一个进程并补上期间发生的事；⌥⌘Q 退出并结束所有会话。

### Sidebar and overview / 侧栏与总览
- The sidebar groups sessions under collapsible projects, shows each session's last reply and a time that fits its state (本轮用时 · 已等 3m · 5m 前), and ⌘1–⌘9.
  侧栏按项目分组、可折叠；每个会话显示最后一句回复和随状态变化的时间；⌘1–⌘9 切换。
- Session titles come from the agent's own name for the conversation; rename by double-clicking the title.
  会话标题用 agent 自己起的名字；双击标题可重命名。
- Overview (⇧⌘A): a list that opens a session's terminal in place, and a board of status cards with a session overlay.
  总览（⇧⌘A）：列表里原地展开终端，看板用状态色块卡片并可打开会话浮层。
- Notifications name the project and session and say what the agent asked or answered; finishes within a second are merged. 等你处理 is now magenta.
  通知写明“项目 · 会话”和问题或最后一句回复，一秒内的多个完成合并成一条；“等你处理”改用品红。
- A new welcome page, and ⌘B / ⇧⌘B for the left / right panels.
  新的欢迎页；⌘B / ⇧⌘B 切换左 / 右侧栏。

### Worktrees / Worktree
- ⌘N opens a new-session sheet: a new worktree or the current folder, the base branch, the agent; the worktree is created in the background and copies ignored files listed in `.worktreeinclude`.
  ⌘N 打开新建会话面板：新 worktree 或当前目录、基于哪个分支、用哪个 agent；worktree 在后台创建，并按 `.worktreeinclude` 复制被忽略的文件。
- `.tr/settings.toml` scripts (setup / run / archive / test) run after you approve them; every worktree gets its own `TR_PORT` block and a Run button.
  `.tr/settings.toml` 的 setup / run / archive / test 脚本经你确认后运行；每个工作目录有自己的 `TR_PORT` 端口段和 Run 按钮。
- Merge sheet (⇧⌘M): checks ahead / behind, conflicts and uncommitted work, then squash, merge or rebase without leaving a half-done state; conflicts can be handed to the agent.
  合并面板（⇧⌘M）：先检查领先 / 落后、冲突和未提交改动，再 squash / merge / rebase，失败不留半截；冲突可以交给 agent 处理。
- Archive a worktree and bring it back later from ⌘K 历史.
  可以归档 worktree，之后在 ⌘K“历史”里恢复。

### Right panel / 右侧栏
- Browser per worktree (terminal links open there, sign-in pop-ups work), Git graph and changes with unified or side-by-side diffs, a Worktree list and a file tree.
  每个 worktree 一个内置浏览器（终端里的链接在这里打开，支持登录弹窗）；Git 图谱与变更（统一或并排 diff）；Worktree 列表；文件树。
- Comment on diff lines and send them to the agent; a background reviewer can turn its findings into such comments (设置 · 自动化, off by default).
  可以在 diff 行上评论并发给 agent；后台审阅能把发现的问题变成评论（设置 · 自动化，默认关）。
- Ports a session listens on show up in the sidebar and the overview.
  会话监听的端口显示在侧栏和总览里。

### Context, todo and plan usage / 上下文、todo 与额度
- Each session header shows the agent's todo progress, how full its context window is and its vendor's plan usage. Click for the details: the context curve over recent turns with compactions, cache and cost figures, each plan window's pace and when it would run out at this rate, and which sessions used it.
  会话头显示 todo 进度、上下文占用和该厂商的额度。点开看详情：最近几轮的 context 曲线和压缩点、缓存与折算成本、每个额度窗口的进度和按当前速度何时用完、各会话用了多少。
- A system notification at 75 %, 90 % and when a plan window is used up (设置 · 自动化 · 额度提醒).
  额度用到 75%、90% 和用完时各提醒一次（设置 · 自动化 · 额度提醒）。
- This also works for a `claude` or `codex` you type yourself in a plain Wavi terminal. Nothing in your global Claude or Codex config is changed.
  在普通终端里自己敲的 `claude` / `codex` 也一样；不会改动你的 Claude / Codex 全局配置。

### Known limitations / 已知限制
- Still unsigned (ad-hoc): after downloading, run `xattr -cr /Applications/Wavi.app` once.
  仍未签名（ad-hoc）：下载后需要运行一次 `xattr -cr /Applications/Wavi.app`。
- Plan usage appears after the agent's first reply; Codex plan figures on a real ChatGPT account have not been verified yet.
  额度要等 agent 第一次回复后才出现；Codex 在真实 ChatGPT 账号下的额度数据还没有验证过。

## [0.1.1] - 2026-10-15

Reliability release: agents no longer get lost to a click, a restart or a crash.
可靠性版本：agent 不会再因为误点、重启或崩溃而丢失。

### Sessions survive / 会话不再轻易丢失
- Closing the window only hides it; agents keep running. ⌘Q asks first when sessions are running or waiting for you.
  关闭窗口只是隐藏，agent 继续运行；有运行中或等你处理的会话时，⌘Q 会先确认。
- After a restart, a Claude Code / Codex session resumes its previous conversation (`--resume`) the first time you open it.
  重启后第一次打开会话时，用 `--resume` 接上原来的对话。
- Closing a running session (now also ⌘W) or removing a project with running sessions asks first.
  关闭运行中的会话（新增 ⌘W）或移除有运行中会话的项目前会确认。
- If the terminal engine crashes it restarts automatically, and affected sessions offer 全部恢复.
  终端进程崩溃后自动重启，受影响的会话可一键全部恢复。
- Workspace, drafts and window position are saved by the app itself (migrated automatically).
  工作区、草稿和窗口位置改由应用自己保存（自动迁移）。

### Honest status / 状态更准确
- New session states: 正在启动 / 未启动 · 点击恢复 / 等你确认：信任此文件夹 / 已退出, with cards that say what to do.
  新增启动中、未启动、被首次弹窗挡住、已退出等状态，并给出下一步操作。
- The composer is disabled when no agent is running, so text is never run as a shell command.
  没有 agent 运行时输入栏停用，文字不会被当作 shell 命令执行。
- `/clear` no longer freezes a session as 已退出; interrupted turns return to 空闲 within seconds.
  `/clear` 后状态不再卡死；被中断的回合几秒内回到空闲。
- Missing `claude` / `codex` command or a deleted project folder is reported with a hint instead of failing silently.
  找不到 `claude` / `codex` 命令或项目目录被删除时会明确提示。
- Hooks self-heal; when they are unavailable the header says status follows the terminal title.
  hooks 会自愈；不可用时标题栏会提示状态仅按终端标题判断。

### Also / 其他
- Settings is a dialog in the main window; the sidebar opens projects (⌘O) and starts sessions from each project; the composer and prompt bar are floating cards.
  设置改为主窗口内弹窗；侧栏可直接打开项目（⌘O）并在项目里新建会话；输入栏和选项条改为悬浮卡片。
- Packaged builds no longer include Reload / Developer Tools.
  正式版去掉了“重新加载 / 开发者工具”。

## [0.1.0] - 2026-10-14

First public release. Unsigned (ad-hoc signature): see the README for the one-time `xattr -cr`.
首个公开版本。仅 ad-hoc 签名，首次打开前请按 README 运行一次 `xattr -cr`。

### Terminal / 终端
- Real PTY terminals (xterm.js + node-pty in a utility process), many sessions in parallel, each agent keeps its native TUI.
  真实 PTY 终端，多会话并行，agent 保留原生 TUI。
- Projects and sessions with a status sidebar; Claude Code and Codex launch per session.
  项目与会话侧栏；每个会话可启动 Claude Code 或 Codex。

### Composer / 输入栏
- A real text editor for prompts: select and delete, IME-safe for Chinese input, drafts saved per session, image attachments.
  真正的输入栏：可选中删除、中文输入法安全、按会话保存草稿、支持图片附件。
- Measured send protocol (queue while the agent is busy, multi-line paste, first-run dialog guard).
  按实测制定的发送协议（agent 忙时排队、多行粘贴、首次对话框保护）。

### Status and instant replies / 状态与即时回复
- Live per-session status (working, waiting for you, done) from per-launch Claude hooks; system notifications and Dock badge.
  基于每次启动注入的 Claude hooks 显示实时状态；系统通知和 Dock 角标。
- Permission requests and AskUserQuestion answered with one click or the number keys, right above the composer.
  权限确认和选项问题在输入栏上方一键或数字键作答。
- Command palette on ⌘K with CJK-aware search.
  ⌘K 命令面板，支持中日韩文字模糊搜索。
- Hooks never touch `~/.claude/settings.json` or `~/.codex`.
  不会修改全局 agent 配置。

### Appearance and Codex / 外观与 Codex
- Settings window (⌘,): separate Latin and CJK fonts, size, line height, ligatures, solid / gradient / image background, sidebar vibrancy, light and dark themes, live preview. Changes apply to running terminals immediately.
  设置窗口（⌘,）：中英文字体分别设置、字号、行高、连字、纯色 / 渐变 / 图片背景、侧栏毛玻璃、浅色/深色主题、实时预览；修改立即应用到正在运行的终端。
- Codex sessions get live status and app-side approvals through per-launch hooks (trust pinned per launch, nothing written to `~/.codex`). Ctrl+C from an empty composer no longer quits an idle Codex. Verified with Codex 0.142.5 against a local mock model; real-model behaviour is still being validated.
  Codex 会话同样有实时状态和应用内的权限确认（每次启动注入 hooks，按次固定信任，不写 `~/.codex`）；输入栏为空时按 Ctrl+C 不会再让空闲的 Codex 退出。已在 Codex 0.142.5 + 本地模拟模型上验证，真实模型下的表现仍在验证中。

### Known limitations / 已知限制
- Not notarized: run `xattr -cr` once after download (see README). Worktree management and the git graph are planned for later releases.
  未经 Apple 公证，下载后需运行一次 `xattr -cr`。Worktree 管理与 Git 图谱在后续版本。
- Image backgrounds work in the packaged app but not under `npm run dev`. Terminals with a gradient or image background use the slower DOM renderer.
  图片背景仅在打包版生效（开发模式不显示）；使用渐变或图片背景时终端改用较慢的 DOM 渲染。

### Distribution / 发布
- Signed ad-hoc `.dmg` and `.zip` for Apple Silicon (arm64) and Intel (x64); macOS 13 or later.
  提供 Apple 芯片（arm64）和 Intel（x64）的 `.dmg` 与 `.zip`，需要 macOS 13+。
- The app tells you when a newer GitHub release exists (one notification per version; nothing is downloaded or installed automatically). No telemetry.
  有新版本时提示一次（不会自动下载或安装）；无任何遥测。

[Unreleased]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.26.0...HEAD
[0.26.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.25.0...v0.26.0
[0.25.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.24.0...v0.25.0
[0.24.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.23.0...v0.24.0
[0.23.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.22.0...v0.23.0
[0.22.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.21.0...v0.22.0
[0.21.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.20.0...v0.21.0
[0.20.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.19.0...v0.20.0
[0.19.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.18.0...v0.19.0
[0.18.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.16.0...v0.17.0
[0.16.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.15.1...v0.16.0
[0.15.1]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.15.0...v0.15.1
[0.15.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.12.3...v0.13.0
[0.12.3]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.12.0...v0.12.3
[0.12.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.11.0...v0.12.0
[0.11.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.8.1...v0.9.0
[0.8.1]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/meloer101/Wavi-Your_next_ADE/compare/v0.1.1...v0.3.0
[0.1.1]: https://github.com/meloer101/Wavi-Your_next_ADE/releases/tag/v0.1.1
[0.1.0]: https://github.com/meloer101/Wavi-Your_next_ADE/releases/tag/v0.1.0
