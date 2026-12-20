# Wavi — agent guide

macOS terminal for running many CLI coding agents (Claude Code, Codex) in parallel. Electron + xterm.js + node-pty + React 19 + zustand, built with electron-vite.

**Native rewrite resumed (PRD §6.21 v1.334, 2026-12-14):** new work goes to the Swift app under `mac/`; the Electron app is frozen again (bug fixes only). Since 2026-12-16 (PRD v1.338) the author uses the native app daily: the test build `~/Applications/Wavi Native Test.app` (signed Release from main: `bash mac/install-test.sh` after each batch merge — incremental, in its own cache; while the app runs it swaps in when the author quits it and reopens it; never quit it for them), with the Electron app (`npm run app:install`) kept installed as the fallback. R0 passes after 3 days of that daily use with no WaviMac crash report in `~/Library/Logs/DiagnosticReports`; the two crash kinds never reproduced are no longer a gate (ROADMAP 「进行中：原生重写」 R0). Priority until then: what the author hits in daily use, not measurement-driven tuning. The Electron macOS 26 restyle (ROADMAP 「完成：Electron 换成 macOS 26 外观」) is closed.

- Product spec: `docs/prd/PRD.md` — what the product should become (read the section your task points to before coding). Measured CLI / daemon behaviour is in PRD §6.6–§6.9.
- Route: `docs/ROADMAP.md` — the major route (tech stack, architecture, phases); it changes only when the route does.
- Design source of truth: Figma `x6HGsLiMTk7fWDoKI5YkKh` — screen node IDs are in PRD §5. Use the Figma MCP (`get_design_context` / `get_screenshot`) on the exact node you are implementing.

**Docs (since 2026-12-20).** `docs/prd/` is a folder: `PRD.md` is the whole product spec (when a product decision changes, edit it and add a line to its 变更记录), and a feature, a fix or a design that needs its own write-up gets `docs/prd/YYYY-MM-DD-<feature|fix|design>-<topic>.md`, linked from that 变更记录 line; an L-size change starts with such a design doc. `docs/ROADMAP.md` stays one file, edited only for a major route change (a new tech stack, an important architecture change). Fold new measured findings into PRD §6.

## Commands

```bash
npm run dev        # app with hot reload (own "Wavi Dev" profile, never the installed app's)
npm run app:install:mac  # native Release build → /Applications/Wavi.app (paused since 2026-12-13; not the installed app)
bash mac/install-test.sh  # after each batch merge: main's Release build → ~/Applications/Wavi Native Test.app (the author's daily app)
npm run app:install  # the installed app (since 2026-12-13): /Applications/Wavi.app linked to this checkout; `npm run build` updates it
npm run check      # typecheck + lint + dependency rules (.dependency-cruiser.cjs) + knip (`lint:dead`: unused files, exports, dependencies) + vitest — must pass before merging into main
npm run audit:fields  # on demand, ~3 min, not in check: fields production code writes but never reads (TSV; candidates only)
npm run test:e2e   # build + Playwright Electron smoke test — the full run, once before a release
npm run check:mac  # native app (mac/): layer imports, package tests via xcodebuild, swift format lint, xcodegen + app build; last step of `npm run check`
```

In a fresh worktree run `npm install` first. Finished branches merge into main in batches, only when the author says so (「合并」): until then each checked branch waits unmerged, and the commander does not merge on its own initiative. A batch merge: merge the waiting branches into main one by one, resolving conflicts there; one Sonnet review of the batch's combined diff; then once for the whole batch `npm run check` (with the e2e specs of what changed), `npm run build` in the main checkout and `bash mac/install-test.sh`; when a check fails, fix the branch it points to and rerun only the failing step. While developing, run `npm run typecheck`, `npm run lint` and only the tests of what changed (`npx vitest run <paths>`, `npx playwright test e2e/<spec> --project=parallel` after `npx electron-vite build`). The native app's full `mac/check.sh` (10–25 min) runs once per batch merge, by whoever merges: while developing — executors included — run only the package tests and `-Wavi…Check` launches of what changed, and after a small fix on a branch that already passed, rerun only the step the fix touches, never the whole script again. After the merge, run `npm run build` in the main checkout: the installed Wavi is the Electron app linked to that checkout (`npm run app:install`) and its `wavi` CLI runs that checkout's `out/main/wavi-cli.js`, so a merge without it leaves the app the user is looking at unchanged. A running Wavi keeps the old build until the user quits and reopens it; never quit it for them. The full `npm run test:e2e` runs once before a release. A failure unrelated to the change (load timeouts in the git-heavy tests) is rerun alone, not with another full run.

## Layout and ownership

| Path | What | Owner |
|---|---|---|
| `src/shared/` | Pure, typed contracts and logic shared by main + renderer (`types`, `ipc`, `agent-events`, `settings`, `send-protocol`, `keys`, `session-status`) | integrator — **additive changes only** from tracks, call them out in the commit message |
| `src/main/` | Electron main: window, IPC handlers, (later) hook server, git | integrator; `pty-terminal` adds `src/main/pty/` |
| `src/pty-host/` | utilityProcess owning node-pty | `pty-terminal` |
| `src/preload/` | `window.tr` (implements `TrApi` from `src/shared/ipc.ts`) | `pty-terminal` may change transport, not the `TrApi` shape |
| `src/renderer/app-shell/`, `state/`, `session-io.ts`, `ui/`, `styles/` | Layout, workspace store, integration seam, shared UI atoms, tokens | integrator |
| `src/renderer/terminal/` | `TerminalSurface` + xterm implementation | `pty-terminal` |
| `src/renderer/composer/` | Input box | `composer` |
| `src/renderer/sidebar/` | Status sidebar | `sidebar-ui` |
| `src/renderer/panels/` | Right panel views: browser, git, worktree, files, terminal (panel shells, `src/shared/panel-terminal.ts`), simulator | integrator |
| `src/main/simulator/`, `src/shared/simulator.ts` | iOS 模拟器 view's main side: `simctl`, one serve-sim helper per device on 127.0.0.1, MJPEG frames to the page over a MessagePort, input to the helper's `/ws` (PRD F17 v1.176) | integrator |
| `src/main/hooks/`, `resources/hooks/`, `src/shared/agent-launch.ts` | Per-launch Claude hooks → `AgentEvent` / `PendingPrompt` (M2) | `hooks-bridge` |
| `src/renderer/status/`, `src/shared/session-state-machine.ts`, `src/shared/current-action.ts` | Live status, notifications, Dock badge (M2) | `session-status` |
| `src/renderer/prompt-bar/`, `src/shared/question-keys.ts` | Permission / question bar (M2) | `prompt-bar` |
| `src/shared/session-settings.ts`, `src/shared/terminal-settings.ts`, `src/renderer/session-settings/` | The phone's 会话设置: model / effort / permission for one session (GUI pickers; Claude's TUI by keys) (F22 v1.144) | integrator |
| `src/shared/gui-chat.ts`, `src/main/gui/`, `src/renderer/gui/` | GUI sessions: headless Claude / Codex / ACP agents drawn as a chat (F23) | `gui-sessions` |
| `src/renderer/command-palette/` | ⌘K (M2) | `command-palette` |
| `src/renderer/settings/` | Settings dialog UI (M3; a sheet over the main window) | `settings-ui` |
| `src/renderer/appearance/`, `src/main/appearance.ts`, `src/renderer/theme.ts` | Applying appearance settings (M3) | `appearance-runtime` |
| `src/main/hooks/` (Codex parts) | Codex hooks/approvals (M3) | `codex-adapter` |
| `site/` | Website (website v3, PRD v1.282): Astro project with its own `package.json` (`cd site && npm install && npm run dev`, `npm run check`, `npm test`); the page is the hero, the agent band, eight feature sections (dispatch, board, radar, panes, modes, ship, daemon, phone) each with a drawn Wavi window, the FAQ and a closing screen, composed in `site/src/components/Home.astro` from `components/home/`; every user-visible string is in `site/src/i18n.ts` (English at `/`, Chinese at `/zh/`), the drawings' in-window text stays English and lives with them; the drawings are client scripts in `site/src/scripts/home/` (shell and core primitives, one module per drawing group, `stages.ts` runs them while 30 % in view, `entrances.ts` the scroll reveals), loaded only when `prefers-reduced-motion` is not `reduce`; each section ships a still webp (`site/src/assets/home/still-*.webp`, the first tab for a pair) that is the picture with JavaScript off or reduced motion (`?still` on the page replays a drawing to a fixed frame to re-capture it); hidden entrance states exist only under `html.js`; fonts are self-hosted subsets with their OFL notices (Michroma, Inter, JetBrains Mono, Noto Sans SC, and Google Sans inside the drawn windows; `src/fonts.test.ts`), no Google Fonts request; the Intel/Apple-silicon dmg switch is in `site/src/components/Ctas.astro` (the FAQ is `<details>`); deployed to Vercel only (project `wavi`, root `site/`, https://wavi.autos; pushes to main deploy it); design is the Figma page 「官网·新风格探究‘」, frame S8 `2189:2` | integrator |
| `mac/` | Native Mac app (PRD §6.21, ROADMAP 「进行中：原生重写」): SwiftUI / AppKit, macOS 26, Swift 6. `cd mac && xcodegen` writes `WaviMac.xcodeproj` from `project.yml` (git-ignored; app `WaviMac`, bundle `app.wavi.mac.dev` for Release — the installed app — and `app.wavi.mac.debug` for Debug, so checks never read or write the installed app's defaults, until N5). The logic is the local package `WaviPackage`: `WaviKit` (pure logic, no dependencies) ← `WaviCore` (depends on WaviKit and the local `ios/Packages/Ristretto255` package, nothing else) ← the app; `WaviDaemon` (executable: owns the PTYs, the hook socket, and hosts WaviCore's dispatch engine while no app is attached) depends on WaviKit and WaviCore, and `WaviCli` (executable: the `wavi` command agents run, embedded in the app's Contents/MacOS so dispatch needs no Node and no checkout) depends on WaviKit only — the package's target dependencies are the dependency rules, add no other edges; the app may import WaviKit directly (it comes with WaviCore), and `mac/check.sh` refuses AppKit / SwiftUI / UIKit / WaviCore / CRistretto255 imports in WaviKit, AppKit / SwiftUI in WaviDaemon, and AppKit / SwiftUI / UIKit / WaviCore / CRistretto255 in WaviCli. A TS module ported to Swift gets a `src/shared/<module>.vectors.test.ts` that writes input → output JSON to `WaviPackage/Tests/WaviKitTests/Vectors/` (`WAVI_WRITE_VECTORS=1`, otherwise it fails when stale), and a Swift test replays every vector. UI text: the Swift logic takes a `Lang`, strings live in WaviKit's `Localizable.xcstrings` with the Chinese text as keys; run the package tests with xcodebuild (`npm run check:mac`), since plain `swift test` does not compile the catalog. Format: `swift format` with `mac/.swift-format` | integrator |
| `ios/` | iPhone app (PRD F22): native SwiftUI, iOS 26, Swift 6. `cd ios && xcodegen` writes `Wavi.xcodeproj` from `project.yml` (generated, git-ignored); `xcodebuild test -scheme Wavi -destination 'platform=iOS Simulator,name=iPhone 17 Pro'` runs `WaviTests`. Crypto matches the Mac byte for byte against `src/shared/remote-vectors.json`, and status words, agent names and marks, icons and branch words come from the desktop through `Resources/Shared.json` and `Assets.xcassets/{Agents,Icons}` — all written by `src/main/remote/vectors.test.ts` / `phone-assets.test.ts` (`WAVI_WRITE_VECTORS=1` / `WAVI_WRITE_PHONE_ASSETS=1`), never edited by hand. ristretto255 for the PAKE is vendored from libsodium in `Packages/Ristretto255` (ISC). The Live Activity (Dynamic Island, Lock Screen) is the `WaviActivity` widget extension: the app builds its state (`Wavi/Model/ActivityState.swift`), `LiveActivity/` is compiled into both targets (attributes, the `LiveActivityIntent` buttons, which answer only in the app's process). The simulator caps Live Activities system-wide, so other apps' activities can make `Activity.request` fail; test on a fresh simulator. Design is Figma sections 46′ / 46″ / 47; signing team `U9XR52C9HW`, bundles `app.wavi.remote` and `app.wavi.remote.activity` | integrator |
| `build/`, `electron-builder.yml`, `.github/workflows/release.yml`, `src/main/updates.ts` | Packaging, icon, update check (M3) | `release` |

Stay inside the directories your task owns. If you truly need a change elsewhere, keep it minimal and say so in the commit message — don't refactor shared files.

## Conventions

- Every agent, not just two: research, comparisons, designs and code that touch agents cover all the agents Wavi supports (`src/shared/agents.ts`, GUI drivers in `src/shared/gui-agents.ts`), not only Claude Code and Codex. List the ones that could not be measured or checked (not installed, no access) instead of leaving them out.
- TypeScript strict; no `any`. Pure logic goes in `src/shared/` or a feature's `*.ts` file with a colocated `*.test.ts` (Vitest).
- Styling: CSS Modules (`*.module.css`). Colors, spacing, radii and type **only** via variables in `src/renderer/styles/tokens.css`. Verify both themes (`<html data-theme="dark|light">`).
- Design taste: quiet and systematic — neutrals near chroma 0 (the dark solid palette carries a faint cool tint), color only for status, hierarchy from type/alignment/hairlines, small radii, no cards/gradients/decorative captions. Status is never color-only (StatusGlyph shape + text).
- Figma hand-off: screenshot and look at every changed screen before reporting, not a sample; a component edit counts as changing every screen that uses it. Render with `get_screenshot` in a separate call (CJK in text set during the same `use_figma` call can render blank).
- Icons: the desktop draws SF Symbols (PRD v1.322): the name is chosen only in `src/shared/symbols.ts` (main renders it, `src/main/symbols.ts`) and drawn only through `src/renderer/ui/icons.tsx` (add a name there when you need a new one), coloured like the text, `size={16}`. The phone keeps Hugeicons stroke-rounded from `src/renderer/ui/glyphs.ts`.
- CJK: always keep a CJK family in font stacks; CJK occupies 2 terminal cells.
- UI copy in Chinese and English side by side: `defineMessages({ zh, en })` from `src/shared/i18n.ts` (lint allows Chinese only there; the phone's is `ios/Wavi/Resources/Localizable.xcstrings`). Code, comments, commit messages in English. Conventional Commits (`feat(composer): …`).
- Security: `contextIsolation` + `sandbox` stay on; renderer reaches the system only through `window.tr`. Validate every IPC payload in main. Folder roots from the renderer must be workspace folders (`isWorkspaceDir` / `isProjectRoot`); the renderer declares those folders, so this keeps a wrong path out and is no boundary against a renderer that is not ours. Every agent runs as the same user, so the hook socket token only keeps other users out, not one session's agent from another's.
- No commands that ask for Screen Recording (`screencapture`, a screen grab from the shell): macOS opens System Settings on the user's screen. Screenshots of the native app come only from its own `-WaviSnapshot` / `-WaviSnapshotDark`; if a snapshot batch brings up a permission prompt, stop the batch and tell the user.
- Never write to the user's global agent config (`~/.claude/settings.json`, `~/.codex/*`) on Wavi's own initiative. Hooks are injected per launch (PRD §6.2). The one exception is the user-level instruction file (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, …) the user edits in 设置 · 指令 (PRD F27).
- Adapted third-party code: MIT / Apache-2.0 / BSD / ISC only, attribute in file header and `THIRD_PARTY_NOTICES.md`.

## Model roles

Three models work on this repo. Your role comes from how you were started, not from what the task looks like.

| Role | Model | Started as | Owns | Does not |
|---|---|---|---|---|
| Commander | Fable | the session the user talks to | requirements, acceptance criteria, the plan, briefs, every decision, Figma work, checking each result, the report to the user | write the code of a change larger than small; pass on a report it has not checked |
| Executor | Claude Code on Opus 5.5, effort high | `wavi run claude --model claude-opus-5-5` (own worktree and branch; high effort comes from `modelSettings` in the user's Claude settings) | the implementation its brief describes, the checks the brief names, commits on its branch, `wavi report` | decide product or scope questions, touch files outside the brief, merge or push |
| Reviewer / searcher | Sonnet | the Agent tool with `model: "sonnet"` (`Explore` or `general-purpose` to search, `architecture-reviewer` to review) | code search, web research with sources, an independent review of a diff | edit files, answer with a redesign in place of findings |

Who does which work:

- A small change (1–2 files, no change to an interface, a data model or a dependency direction): the commander makes it itself, since a brief costs more than the change. Anything larger goes to the executor, after the user has confirmed the plan.
- A search with a known target (one file, one symbol, one page): the commander. A broad one (many files, several sources, the web): Sonnet.
- Review: Sonnet, once per batch merge, on the combined diff. It adds a second read; it does not replace the commander reading the diff and running the checks.

The loop:

1. Commander: acceptance criteria as commands or observable behaviour, then the plan. Sonnet gathers context first when the search is broad.
2. Commander: commit what the executor needs (`--base head` copies no uncommitted change), `wavi run claude --model claude-opus-5-5` with the brief, end the turn.
3. Executor: implement, run the brief's checks, commit, `wavi report`.
4. Commander: `wavi read <id>`, read the diff, run the acceptance checks itself in that worktree.
5. Sonnet: review the diff, by risk: every unit that touches the daemon, storage, a data path or security; UI units once at the end of their phase. The review of each batch merge stays.
6. Commander: open the lines each finding cites, drop the ones that do not hold, send the rest to the executor in one `wavi send <id>`; back to 4.
7. Commander: the report to the user; the branch waits unmerged. When the author says 「合并」, the batch merge in Commands for every waiting branch, then the report. Pushing still needs the user's word.

Hand-offs. The executor and Sonnet see nothing of the commander's conversation, so each one stands alone:

- Brief to the executor: the goal in one sentence with its PRD section or Figma node; the approach already decided (what to reuse, where new code goes), so the executor does not decide it again; files in scope and files off limits; the exact check commands and their expected results; done means committed on its branch and a `wavi report` with what changed, each check's output and open questions; when the approach does not work or needs a file outside the scope, the executor reports the question and ends the turn instead of working around it.
- Search request to Sonnet: the question; what is already known or ruled out; where to look; the answer comes back conclusion first, each claim with `path:line` or a URL, anything not found or inferred marked as such, within a stated length.
- Review request to Sonnet: the commit range, the acceptance criteria, the docs that bind the change. Not the plan's reasoning and not the commander's opinion of the diff. Findings come back most severe first, each with `path:line` and the input that gives the wrong result.

Rules:

- A report is a claim. The record is the diff and the checks the commander ran itself.
- Parallel executors are paced one by one: when one reports, check it and dispatch its next unit at once; never hold a finished executor until the others finish a round.
- One executor session per independent deliverable; a correction goes through `wavi send`, never a second session. Parallel sessions only for parts that share no files and do not depend on each other.
- After two correction rounds that fail the same check, the commander stops sending: it rewrites the plan or writes the change itself, and tells the user which and why.
- When a decision rests on one fact from a search, the commander reads that source itself.
- The executor and Sonnet put their questions in their report. Only the commander asks the user.
- When a tool can only put the result somewhere other than where the user asked (a card that can only go under your own card, a branch, a file, a location), tell the user and let them choose before running it; do not run it and mention the difference afterwards.
