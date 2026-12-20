# 设计：派发挪进常驻后台，关掉 Wavi 也照常派发（L 档）

> 2026-12-20 · 作者要「像 herdr 那样关掉之后还能运行」· 改 ROADMAP「进行中：原生重写」的进程分工 · 原生版（`mac/`）

## 现状（读代码，2026-12-20）
- `WaviDaemon` 已拿着所有终端、GUI 会话的 agent 进程和 hook socket，app 退出后照跑（`WaviDaemon/Daemon.swift:1-4`）；只依赖 WaviKit，不懂会话状态和派发。
- 派发全在 app 主线程：`WaviMac/Dispatch/DispatchHub.swift`（请求、限额、确认卡、汇报队列、投递、tell、handoff）+ `WaviCore/DispatchService.swift`（每会话目录、req/res 文件、token）。状态来自 app 的 `StatusStore`，会话树来自 app 的 `WorkspaceStore`。
- app 关着时：`wavi` 5 秒后报 Wavi 不可用；子会话结束了也没人汇报；hook 只记进 daemon 的日志（每会话 64 条）。

## 参考
| 对象 | 做法 | 用 / 不用 |
|---|---|---|
| herdr-core（https://github.com/herdrdev/herdr-core ，Apache-2.0） | holder 拿终端，core 维护屏幕和 API；派发、父子关系、汇报都在 core；窗口 app 只是客户端 | 用它的分工：派发归常驻进程，app 是客户端 |
| Wavi 自己的定时任务（`WaviDaemon/Lifecycle.swift` WakeTimer） | 到点时 app 不在就 `open -g -j` 隐藏拉起 app | 方案 B 的基础 |

## 方案
| 方案 | 做法 | 改动 | 风险 | 回退 |
|---|---|---|---|---|
| A 派发常驻 daemon（推荐） | 派发引擎进 WaviCore，daemon 一直托管它；app 通过 daemon 协议读派发状态、点确认 | 大：3 期 | daemon 加 WaviCore 依赖；会话记录两方写 | 每期单独可回退 |
| B 需要时隐藏拉起 app | daemon 看到 req 文件或汇报、而 app 不在时，`open -g -j` 拉起 app 处理 | 小：daemon 2–3 个文件 | 退出后 app 进程会自己回来 | 删掉一个触发点 |

## 方案 A 分期（每期一个分支，单独验收）
- **P1 抽引擎（行为不变）**：`DispatchHub` 里不碰界面的部分（请求处理、限额、汇报队列与定时 flush、投递选择、tell/handoff/held 状态、持久化）挪成 WaviCore 的 `DispatchEngine`，依赖用协议注入：会话目录、状态来源、启动器、投递器、确认器。app 用现有的 store 实现这些协议。验收：所有 Dispatch*/BrowserAgent/Automation 检查和包测试原样通过。
- **P2a daemon 接手（不开新会话）**：WaviDaemon 加依赖 WaviCore（改 Package.swift 注释、`mac/check.sh` 层规则、CLAUDE.md）。没有 app 连着时 daemon 托管 `DispatchEngine`：答 `ls / read / send / report / stop / tell`，子会话结束时把汇报投给派活方（Claude 收件箱、Codex queue、终端打字、Pi 的 `WaviMessages`）。状态用 WaviKit 状态机从它记下的 hook 和进程退出算（没有标题、OSC、屏幕，比 app 粗）。`run / adopt / task / browser / schedule` 回「需要打开 Wavi」。workspace.json 只由 app 写：daemon 托管期间的派发状态写 `dispatch/daemon-state.json`，app 连上时并入后删掉。
- **P2b daemon 开会话**：启动链（`AgentHooks.prepare`、`PlainLaunch`、`WorkspaceStore.prepare`、`GuiLaunchPrep`）挪进 WaviCore；daemon 托管时 `wavi run` 能开 CLI 子会话（建 worktree、起终端），新会话写 `dispatch/sessions.jsonl`，app 连上时并入 workspace.json。GUI 子会话仍要 app。
- **P3 app 变客户端**：确认卡、held、tell、handoff 的界面读 daemon 推来的派发状态，点按钮发回 daemon；app 里的 `DispatchHub` 只剩界面。

## app 关着时不能做的（照现状排队，不报错）
- 顶层会话的 `wavi run` 要你点确认：请求先回「等你在 Wavi 里确认」，打开 Wavi 后卡片在。
- `--ui gui` 的子会话、`wavi browser`：要 app 在（GUI 会话的解析和浏览器都在 app）；回「需要打开 Wavi」，并按方案 B 隐藏拉起 app。
- 子会话卡在权限确认：只能等你打开 Wavi。

## 坏了怎么办
- daemon 崩溃或升级：派发状态在 `state.json`，重启后接着跑；req 文件还在目录里，重新扫一遍。
- app 和 daemon 同时在：只有 daemon 写派发状态，app 只读 + 发动作，不存在两个写者。
- 协议版本不一致：daemon 拒绝派发动作，app 提示更新（沿用 `compatible` 字段）。

## 变更放大测试
- 加一个 `wavi` 命令：改 WaviKit 解析 + `DispatchEngine`（P1 后不碰 app）。
- 加一个投递渠道：只改投递器。
- 改 daemon 协议：WaviKit 协议 + 两端，无法再少（边界本身）。
