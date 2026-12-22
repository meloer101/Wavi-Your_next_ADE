# 每个 agent 都能派活、都能当主理人（PRD v1.380，F21，改 v1.198 的 `canLead`）

作者 2026-12-21：「按道理来说应该是所有 agent 都能当派发和被派发的」；两个待决项都选推荐（首条消息带一句 `wavi --skill`；只能靠说明约束的也能当主理人）。

## 现状（2026-12-21 读代码）
- 被派活：`wavi run` 支持全部 20 个 agent（`CliAgent`）。
- 派活：每个 agent 会话都有 `wavi`（`WAVI_DIR` / PATH），但只有 claude、codex、pi、grok 启动时拿到说明（`Dispatch.systemPromptArgs`），其余不知道它。
- 项目主理人：只有终端里的 claude、codex（`Dispatch.leaderAgents`）。

## 行为
1. **派活说明送到每个 agent**，不写用户的全局配置、不在 worktree 里留文件。按 agent 的通道：
   - 启动参数：claude、pi（`--append-system-prompt`）、codex（`-c developer_instructions=`）、grok（`--rules`）——已有；qwen、codebuddy（`--append-system-prompt`）、auggie（`--rule <文件>`）。
   - 环境变量或 worktree 外的文件（放在 Wavi 自己的会话目录 `WAVI_DIR` 里）：copilot（`COPILOT_CUSTOM_INSTRUCTIONS_DIRS`，目录里一份 `AGENTS.md`）、goose（`GOOSE_MOIM_MESSAGE_FILE`）、kimi（`--agent-file`）。
   - 没有干净通道：opencode、cursor、gemini、amp、kiro、crush、antigravity、dsh、cline、droid（opencode 的 `OPENCODE_CONFIG_CONTENT` 由它各次启动共用的后台服务进程读取，要 V2 的 `--standalone` 才生效、V1 不认这个参数；kiro 唯一的单次启动通道 `KIRO_AGENT_CONFIG_DIR` 会让用户自己的 agent 不可见。实现时改归此类，2026-12-22）。Wavi 发给它的第一条消息（派活的任务、任务卡、审阅）开头加一句：「You are running inside Wavi: run `wavi --skill` to learn how to hand work to other agents.」；用户自己新开的空白会话不带。
2. **任何终端 agent 都能当项目主理人**（GUI 会话仍不能）。新建会话面板的 agent 菜单不再灰掉它们。
   - 硬限制（禁编辑类工具、保留 shell，`wavi run` 照常能跑）：claude、codex（已有）、pi（`--exclude-tools edit,write`，已实测）、grok（`--deny`，已实测参数存在、规则写法待确认）、qwen、codebuddy、kimi、copilot、auggie。
   - 只靠说明：opencode、kiro、gemini、amp、cline、goose、crush、cursor、antigravity、dsh、droid。它们的主理人说明不写「你的改文件工具已关闭」，改写「不要自己改代码或文件，交给别的会话」。
   - 主理人说明的送法同第 1 条；没有干净通道的，说明放在第一条消息里（主理人的第一条消息是用户发的时候，Wavi 在它前面打进去一段说明）——见实现注意。
3. 参数写错或 CLI 版本不认时，会话照现有的启动失败显示原因（退出码和屏幕），不悄悄降级。

## 实现注意
- 18 家本机没装，参数来自文档（2026-12-21 调研，未实测）：qwen github.com/QwenLM/qwen-code docs；codebuddy codebuddy.ai/docs/cli/cli-reference；auggie docs.augmentcode.com/cli/reference；copilot docs.github.com/en/copilot/how-tos/copilot-cli/add-custom-instructions（已核对）与 …/allowing-tools；opencode opencode.ai/docs/config；goose goose-docs.ai/docs/guides/context-engineering/using-persistent-instructions；kimi kimi.com/code/docs/…/customization/agents；kiro kiro.dev/docs/cli/custom-agents/configuration-reference。每个 agent 的参数旁边注释写来源 URL；本机装了的 claude、codex、pi、grok 用 `<cli> --help` 核对。
- 「主理人的第一条消息是用户发的」时没有 Wavi 的消息可带说明：没有干净通道的 agent 当主理人时，Wavi 在会话启动后先打进一条只含说明的消息（用 `SessionInput.deliver`，同任务卡的打字路径）。
- 报告怎么回到主理人不改：照 `Dispatch.reportChannel`，claude / codex / pi 走原生通道，状态准的 agent 由 Wavi 打进它的终端（用户正在打字时等），其余等用户点「送进去」。v1.198 只开放两家的理由之一就是这个通道，其余 agent 当主理人时报告送达会慢一些、可能要手点，这是已知取舍。
- 派出的子会话现在不带派活说明（`DispatchService.launch` 的 `child`）；本次不改。

## 不做
- GUI 会话当主理人；子会话的派活说明；用 worktree 里的 `AGENTS.md`。

## 验收
- WaviKit 单测：20 个 agent 每个的「说明送法」「主理人参数」与上表一致；`canLead` 对所有终端 agent 为真、对 GUI 为假。
- `-WaviDispatchCheck`（或新的检查）用假 CLI：没有干净通道的 agent 被派活时，第一条消息带那一句；当主理人时先收到说明消息。
- 本机 4 家各开一次真实主理人会话：会用 `wavi run`；pi、grok 的编辑工具确实被禁（让它改一个文件，被拒）。
