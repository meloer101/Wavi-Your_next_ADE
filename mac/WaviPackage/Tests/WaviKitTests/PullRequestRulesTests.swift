// Replays Vectors/pull-requests-main.json (src/main/pull-requests.vectors.test.ts): every text of pull-requests.ts and
// github-board.ts in main, in both languages, and ghLoggedInHosts. The gh and git calls are GhScenarioTests' (WaviCore).
import Testing

@testable import WaviKit

@Suite struct PullRequestRulesTests {
  static let file = Vectors.load("pull-requests-main", as: JSONValue.self)

  /// A text of `key` with `args` in `lang`, as PrText words it.
  static func pr(_ key: String, _ args: [JSONValue], _ lang: Lang) -> String? {
    let t = PrText(lang)
    func s(_ i: Int) -> String { args[i].string! }
    func n(_ i: Int) -> Int { args[i].int! }
    switch key {
    case "noDetails": return t.noDetails(n(0))
    case "invalid": return t.invalid
    case "ghMissing": return t.ghMissing
    case "ghSignedOut": return t.ghSignedOut
    case "creating": return t.creating
    case "notWorktree": return t.notWorktree
    case "detachedPr": return t.detachedPr
    case "isBasePr": return t.isBasePr
    case "noRemote": return t.noRemote
    case "notGitHub": return t.notGitHub(s(0))
    case "noBase": return t.noBase(s(0))
    case "nothingAhead": return t.nothingAhead(s(0))
    case "pushTitle": return t.pushTitle(s(0), s(1))
    case "pushDetail": return t.pushDetail(s(0), s(1))
    case "pushAndCreate": return t.pushAndCreate
    case "declined": return t.declined
    case "pushFailed": return t.pushFailed
    case "pushFailedWith": return t.pushFailedWith(s(0))
    case "createFailed": return t.createFailed(s(0))
    case "exitCode": return t.exitCode(Int32(n(0)))
    case "busy": return t.busy
    case "detachedCommit": return t.detachedCommit
    case "conflicts": return t.conflicts
    case "nothingTicked": return t.nothingTicked
    case "stageFailed": return t.stageFailed
    case "commitFailed": return t.commitFailed
    case "detachedPush": return t.detachedPush
    case "isBasePush": return t.isBasePush
    case "behind": return t.behind(s(0), args.count > 1 ? n(1) : nil)
    case "nothingToPush": return t.nothingToPush
    case "pushedTo": return t.pushedTo(s(0))
    case "failedWith": return t.failedWith(s(0), s(1))
    case "notShown": return t.notShown
    case "fetchFailed": return t.fetchFailed(s(0), s(1))
    case "handlingPr": return t.handlingPr
    case "noOpenPr": return t.noOpenPr
    case "listSeparator": return t.listSeparator
    case "autoMergeFailed": return t.autoMergeFailed
    case "queued": return t.queued(n(0))
    case "autoMerge": return t.autoMerge(n(0))
    case "mergeFailed": return t.mergeFailed
    case "branchSwitched": return t.branchSwitched
    case "otherUpstream": return t.otherUpstream
    case "branchMoved": return t.branchMoved
    case "alreadyMerged": return t.alreadyMerged(n(0))
    case "notThisPr": return t.notThisPr(n(0))
    case "merged": return t.merged(n(0))
    default: return nil
    }
  }

  static func board(_ key: String, _ args: [JSONValue], _ lang: Lang) -> String? {
    let t = BoardText(lang)
    switch key {
    case "rateLimited": return t.rateLimited
    case "signedOut": return t.signedOut
    case "ghExit": return t.ghExit(Int32(args[0].int!))
    case "noJson": return t.noJson
    case "invalid": return t.invalid
    case "notGitHub": return t.notGitHub
    case "unreadable": return t.unreadable
    case "headUnreadable": return t.headUnreadable
    case "fetchFailed": return t.fetchFailed(args[0].string!)
    case "gitExit": return t.gitExit(Int32(args[0].int!))
    default: return nil
    }
  }

  static func check(_ section: String, _ words: (String, [JSONValue], Lang) -> String?) {
    for text in file["texts"]![section]!.array! {
      let key = text["key"]!.string!
      let outputs = text["outputs"]?.array ?? [text]
      for output in outputs {
        let args = output["args"]?.array ?? []
        for (lang, name) in [(Lang.zh, "zh"), (.en, "en")] {
          #expect(words(key, args, lang) == output[name]!.string!, "\(section).\(key) \(args) \(name)")
        }
      }
    }
  }

  @Test func prTexts() { Self.check("pr", Self.pr) }

  @Test func boardTexts() { Self.check("board", Self.board) }

  @Test func loggedInHosts() {
    for c in Self.file["ghLoggedInHosts"]!.array! {
      #expect(PullRequestRules.ghLoggedInHosts(c["printed"]!.string!) == Set(c["out"]!.strings!))
    }
  }
}
