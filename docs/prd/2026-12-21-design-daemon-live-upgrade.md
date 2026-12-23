# 设计：后台进程无损升级（L 档）

> 2026-12-21 · 作者：「先做无损升级」· 原生版 `mac/` · 改 WaviDaemon 的生命周期（ROADMAP 2026-12-21 一行，PRD v1.379）

## 问题
- WaviDaemon 拿着所有终端和 GUI agent 进程，app 退出、升级都不重启它（`WaviDaemon/Daemon.swift:1-4`）；新版 app 也不换掉旧的 daemon：握手里的 `buildId`（`Daemon.swift:290`，可执行文件的 SHA1）app 从不比较。结果：作者机器上的 daemon 是 12-13 从 `/Applications/Wavi.app` 起的，之后所有 daemon 改动都没生效；要生效只能杀掉它，所有会话随之结束。

## 参考
| 对象 | 做法 | 用 / 不用 |
|---|---|---|
| tmux 提案 #5693（https://github.com/tmux/tmux/issues/5693）、tty7 `handoff.rs` | 原地 `execve` 新程序：pid 不变，终端程序仍是子进程（能 `waitpid`）；终端主端和监听 socket 去掉 close-on-exec 带过去；状态写版本化检查点；exec 前先让新程序试解码检查点，失败就不升级 | **用**：Wavi 是单进程 daemon，改动最小，退出码不丢 |
| Herdr（https://herdr.dev/blog/live-updates-without-killing-your-terminal-processes） | 新进程 + `SCM_RIGHTS` 传主端 fd | 不用：新进程不是父进程，拿不到退出码 |
| herdr-core（holder / core 两进程） | holder 永不升级，core 随时换 | 不用（现在）：要把 daemon 拆成两个进程，改动大 |

## 方案：原地 exec
1. **触发**（app）：握手后 app 用同一个函数（挪到 WaviKit）算自带 `Contents/MacOS/WaviDaemon` 的 `buildId`；不同且 daemon 支持升级时，发新消息 `upgrade(path:)`。daemon 不认识这条消息（旧版）时 app 什么都不做，照常用旧 daemon。
2. **daemon 升级**：校验 path（绝对路径、名为 `WaviDaemon`、在 `.app/Contents/MacOS/` 里、可执行）→ 停止接新连接和新请求，冲刷磁盘快照、hook 日志、派发状态 → 写检查点（版本号；每个终端会话的 id、pid、主端 fd、大小、cwd、元数据、屏幕快照（最多 2000 行历史、输入模式、标题）、已回收但还没报出的退出码；每个 GUI 管道会话的 pid 和 fd；daemon socket 和 hook socket 的监听 fd；token、wake）→ 用 `新程序 --check-checkpoint <文件>` 试解码，失败则回 app 原因、恢复服务、不升级 → 去掉这些 fd 的 close-on-exec → `execve(新程序, --dir … --socket … --resume <检查点>)`。
3. **新程序 `--resume`**：读检查点，用带过来的 fd 重建读写、屏幕（快照写进新镜像，再缩放一次让全屏程序重画）、子进程回收（仍是父进程），接管监听 socket，删掉检查点文件，然后照常 `accept`。派发托管状态从 `dispatch/daemon-state.json` 恢复（P2a 已有）。
4. **app 侧**：发出 `upgrade` 后连接会断开，app 按「升级中」处理：不标记会话丢失、不另起 daemon，重连同一个 socket；重连后 `buildId` 应等于自带的，否则记日志并停止重试升级。

## 失败与取舍
- exec 前任何一步失败：旧 daemon 继续服务，会话不受影响；exec 后重建失败：会话丢失（同 tmux 提案，靠试解码把概率压低）。
- 屏幕按快照重建，和 app 重新连上时用的是同一份（2026-12-22 起；原来回放最近 256K 输出，更早设置的输入模式会丢，第二次升级后屏幕几乎为空）；全屏程序可能要重画一次。
- 某个终端恢复失败：app 报告进程结束，不重新执行启动命令（可能带着已经发过的首条任务）。
- 第一次没法无损：现在跑的 daemon 是旧版，不认识 `upgrade`。作者需要手动重启一次，之后的升级都无损。
- 没做：holder/core 拆分、跨机器、降级到更旧的 daemon（试解码失败即拒绝）。

## 验收
- WaviDaemonTests：起两个终端会话（一个持续输出、一个 `sleep`）和一个 GUI 管道会话，升级到同一个可执行文件 → pid 不变、输出继续、输入有效、`sleep` 结束时拿到退出码、hook socket 仍收得到 hook、`wavi ls` 仍有回答；升级到坏文件 → 拒绝，会话不受影响。
- app：buildId 不同 → 发 `upgrade`，会话不进「丢失」；旧 daemon 不认识 → 无动作。
