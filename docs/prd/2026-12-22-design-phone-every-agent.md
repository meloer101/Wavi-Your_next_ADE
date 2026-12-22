# 设计：手机上每个智能体都能打开、查看、操作（L 档）

> 2026-12-22 · 作者：「首先我们要保证能够在手机上打开、查看、交互所有的我们支持的agent」· 改 `mac/` 和 `ios/`（PRD F22、F23）· 第 1 期 2026-12-22 做完（PRD v1.388），第 2 期见 [2026-12-22-design-phone-terminal.md](2026-12-22-design-phone-terminal.md)

## 问题
- 手机的对话只来自 transcript 文件，路径只由 Claude / Codex 的 hooks 给出（`WaviCore/TranscriptMeter.swift:60`、`RemoteService.swift:345`）；GUI 会话只有 Claude 装 hooks（`GuiLaunchPrep.swift:37`）。其余 17 家的 GUI 会话在手机上是空白。
- 手机发出的消息要等对话里出现它才算发出（`AppModel.swift:116`）。没有对话，就一直停在「思考中」计时，一轮做完也不停。
- 终端会话只有 Claude 和 Codex 有对话。Crush、Antigravity 没有 GUI，在手机上只能是空白。

## 参考
| 对象 | 做法 | 用 / 不用 |
|---|---|---|
| Paseo（github.com/getpaseo/paseo/blob/main/docs/architecture.md） | 各家 provider 的事件统一成一条 timeline，推给所有客户端；手机也有终端 | 用：手机读统一后的状态，不读各家文件 |
| T3 Code（github.com/pingdotgg/t3code/blob/main/docs/internals/01_architecture.md） | 各家协议的差异留在适配器后面，客户端只读能力，不看是哪一家 | 用：手机不按智能体写分支 |
| Orca（orca.dev/docs/mobile） | 支持的智能体用 Chat UI，其余看终端，并有 Tab、Ctrl 按键行 | 用在第 2 期：没有对话的会话显示终端 |

## 方案
**第 1 期 · GUI 会话（18 家）**：Mac 上的 `GuiState.items` 已经是手机用的 `ChatItem`，直接推给手机。
1. `RemoteWindowSide` 把手机正在看的 GUI 会话的 items、正在写的文字、排队消息和启动失败原因交给 `RemoteService`，与现有的 `guiPrompts` 同一条路，每 100 ms 最多一次。
2. `FeedHub` 多一种来源：有 GUI 状态就用它，否则照旧读文件；来源切换时发 `reset`。分页和只推变化部分照旧。
3. 协议的 `feed` 事件和首页只加可选字段 `live`、`queued`、`failure`，协议号不变；旧手机忽略它们，也能看到对话。先改 `src/shared/remote.ts`，再重新生成 wire samples。
4. 手机画出正在写的文字、排队消息、启动中和启动失败。消息由 Mac 的对话或排队确认，不再比较两台设备的时钟；一轮结束时清掉计时。

**第 2 期 · 终端会话（20 家，含 Crush、Antigravity）**：没有对话来源的终端会话显示终端画面，能输入、能按 Esc / Tab / 方向键 / Ctrl。这会推翻 F22「不做：在手机上看终端画面」，界面先出 Figma，另写设计。

## 失败与取舍
- 智能体起不来：手机显示原因和「重试」，不留空白页。Mac 断开：照旧显示缓存。
- 放弃「给每家写 transcript 解析器」：17 种格式，每家升级都可能坏，而且不能逐字显示。
- Claude 的 GUI 会话也改用 GUI 状态，换来逐字显示；GUI 状态还没有内容时先读文件。

## 变更放大
- 新增一家 ACP 智能体：手机端 0 个文件。对话多一种条目：`TranscriptChat.swift`、`remote.ts`、手机的 `Wire.swift` 和 `SessionView.swift`（跨端协议固有）。

## 第 1 期验收
1. 单测：FeedHub 的 GUI 来源覆盖首页、翻页、增量、逐字、来源切换；18 家的协议类型（Claude、Codex、Pi、ACP）各用假驱动跑一轮。
2. 真机跑通本机装了的 6 家（Claude、Codex、Pi、Grok、Cursor、DeepSeek Harness）：新建、打开旧会话、发消息、逐字出现、停止、换模型或模式；智能体会问权限时在手机上回答。
3. 其余 12 家本机没装，只有假驱动结果，报告里逐家写「未验证」。
4. 启动失败、Mac 断开重连、一轮结束三种情况都不留「思考中」。
