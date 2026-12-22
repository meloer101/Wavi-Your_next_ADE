# 设计：手机上的终端会话（L 档）

> 2026-12-22 · 作者选 Figma `2776:4352` 的 A：「终端的话按手机宽度重排就行」· 接 [2026-12-22-design-phone-every-agent.md](2026-12-22-design-phone-every-agent.md) 第 2 期（PRD F22）

## 问题
终端会话只有 Claude 和 Codex 有对话可看，其余 18 家（含只有终端的 Crush、Antigravity）在手机上是空白。

## 参考
| 对象 | 做法 | 用 / 不用 |
|---|---|---|
| Orca（orca.dev/docs/mobile） | 手机镜像桌面终端，按键行有 Tab、⇧Tab、Ctrl | 用：按键行。不用：整屏缩放 |
| Paseo（paseo.sh/docs、CHANGELOG 0.15.0） | 手机终端原生绘制，重连恢复历史 | 用：原生绘制、带历史行 |
| T3 Code（t3.codes/docs/remote-access） | 手机上另跑一份 Ghostty 终端内核 | 不用：手机要多一个依赖，还要自己追输出流；Mac 已经有算好的屏幕 |

## 方案
1. **取屏**：Mac app 的 SwiftTerm 已有每个终端的屏幕（有面板的在 `EngineView`，没有的在 `HeadlessScreen`）。手机看着时，窗口每 100 ms 读一次屏幕行和新滚出去的行，交给 `RemoteService`；不改 `WaviDaemon`，不用重启它。
2. **传输**：`RemoteTerminals`（新文件，WaviCore）按会话留最近 500 行，只推变了的行。一行是若干段：文字、前景色、背景色、样式、是否宽字符。颜色传 ANSI 编号或 RGB，由手机按深浅色画。
3. **尺寸**：手机报自己的列数和行数，终端真的变成这个尺寸，程序自己重排。Mac 上这个终端同时变窄；手机离开或断开后恢复。两台手机同时看时，以后打开的为准。
4. **输入**：文字走现有的 `send`（含「有菜单时不打字」的保护）。新请求 `terminal-key`（esc、tab、⇧tab、方向键、回车、ctrl+字母）和 `terminal-scroll`（全屏程序里翻页）。
5. **手机页**：`RemoteSession.terminal` 为真时，会话页换成终端页；按键行默认收起，点键盘按钮打开，智能体等你时自动出现。

协议只加字段、请求和事件，协议号不变；旧 Mac 不发 `terminal`，手机照旧显示对话页。

## 失败与取舍
- 断线：最后一屏留着，显示现有的离线提示；重连后重发尺寸，整屏重来。
- 放弃推原始字节流：手机要自带终端内核，还要处理断点续传。
- Claude 和 Codex 的终端会话照旧显示对话，不加切换。

## 变更放大
新增一家终端智能体：0 个文件。换终端引擎：`TerminalSurface.swift` 和 `Terminals.swift`（PRD 已规定只有它们认识引擎）。

## 验收
1. 单测：只推变化的行、历史行上限、后来的手机拿到整屏、离开后不再推、按键对应的字节。
2. 假手机对假终端程序：尺寸变成手机的，画面、按键、滚动、发文字都到；离开后尺寸恢复。20 家的 CLI 中除 Claude、Codex 外的 18 家逐家打开一次（模拟程序）。
3. 模拟器截图对照 Figma T1、T2、T3、T4，深浅两种。
