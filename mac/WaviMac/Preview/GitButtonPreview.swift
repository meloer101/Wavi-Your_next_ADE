// The preview's drawn git button (Figma 139H / 139I / 139O), in Debug builds only: `-WaviGitPreview menu` is a worktree
// with 3 uncommitted files, 2 commits to push and 3 behind its base (提交 first, the ⌄ menu opened), `conflict` a rebase
// stopped on 2 files (解决冲突 first, the menu opened), `result` the button after a 提交 (推送 ↑1) with its result line.
// Without the flag the preview draws the `menu` state, closed. The facts go through GitButton.state like a real
// worktree's.
import Foundation
import WaviKit

#if DEBUG
  enum GitButtonPreview {
    enum Look: String {
      case menu, conflict, result
    }

    static var look: Look? { UserDefaults.standard.string(forKey: "WaviGitPreview").flatMap(Look.init(rawValue:)) }

    /// The ⌄ menu opens at launch (139H, 139I).
    @MainActor static var opensMenu: Bool { look == .menu || look == .conflict }

    static func fromDefaults() -> (state: GitButtonState, result: GitResult?) {
      let lang = WorktreeGit.lang
      switch look ?? .menu {
      case .menu:
        return (GitButton.state(facts(uncommitted: 3, ahead: 2, behindBase: 3, operation: nil), lang: lang), nil)
      case .conflict:
        let rebase = ShipOperation(kind: .rebase, unresolved: ["src/cookie.ts", "src/jar.ts"])
        return (GitButton.state(facts(uncommitted: 2, ahead: 2, behindBase: 0, operation: rebase), lang: lang), nil)
      case .result:
        let state = GitButton.state(facts(uncommitted: 0, ahead: 1, behindBase: 0, operation: nil), lang: lang)
        let result = GitResult(
          serial: 1, ok: true, text: String(localized: "已提交 \(String(3)) 个文件"), detail: "Bake the cookies",
          undo: .commit("4c1b2a9"))
        return (state, result)
      }
    }

    private static func facts(uncommitted: Int, ahead: Int, behindBase: Int, operation: ShipOperation?) -> GitFacts {
      let ready = ShipReady(
        branch: "jacoy/cookie", base: "main", remote: "origin", baseProtected: false, suggested: .pr,
        uncommitted: uncommitted, ahead: ahead, merged: false, baseBehindUpstream: 0, baseUnpushed: 0, openPr: nil,
        head: "4c1b2a9", gh: .ready, remoteOnGitHub: true, operation: operation, behindBase: behindBase,
        baseConflicts: [], pushed: true, upstream: ShipUpstream(ahead: ahead, behind: 0), baseRemote: "origin",
        pullFrom: nil)
      return GitFacts(
        preflight: .ready(ready), remembered: .pr,
        local: GitLocal(
          branch: "jacoy/cookie", base: "main", ahead: ahead, uncommitted: uncommitted, trackedUncommitted: uncommitted),
        pr: nil, prMerged: false, isMain: false, projectRoot: "/Users/preview/code/cookie", gh: .ready,
        agent: "Claude Code", sessions: [.idle], radarConflicts: [])
    }
  }
#endif
