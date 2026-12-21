// What the app takes from the Mac's src/shared instead of its own copy (Resources/Shared.json, written and checked by
// src/main/remote/phone-assets.test.ts): status words, agent names, tool words and icons, branch-name words, the link's limits.
import Foundation

struct Shared: Decodable, Sendable {
  struct Agent: Decodable, Sendable, Hashable {
    let id: String
    /// By language (`zh`, `en`): a product name is the same in both, a plain shell's is not (终端 / Terminal).
    let names: [String: String]
    /// Has a logo in Assets.xcassets/Agents; the others show their first letter.
    let mark: Bool
    /// The logo is drawn in its own colours; otherwise in the text colour.
    let color: Bool

    var name: String { names[AppLanguage.current.rawValue] ?? names[AppLanguage.zh.rawValue] ?? id }

    enum CodingKeys: String, CodingKey { case id, names = "name", mark, color }
  }
  struct Words: Decodable, Sendable {
    let adjectives: [String]
    let nouns: [String]
  }
  struct Limits: Decodable, Sendable {
    let photos: Int
    let photoBytes: Int
  }
  struct Pairing: Decodable, Sendable {
    let alphabet: String
    let length: Int
    let defaultPort: Int
  }
  /// A colour that means something (看板's card fills) in both themes, `#rrggbb` or `#rrggbbaa`, from the desktop's tokens.css.
  struct ThemedColor: Decodable, Sendable {
    let dark: String
    let light: String
  }
  /// What a tool row and a summary row say (PRD v1.266 ⑦), from the desktop's gui/model.ts. Templates carry `{n}`,
  /// `{arg}`, `{name}` and `{time}`.
  struct ToolWords: Decodable, Sendable {
    struct Kind: Decodable, Sendable {
      let kind: String
      /// Counts distinct files or pages, not calls.
      var distinct: Bool? = nil
    }
    struct Language: Decodable, Sendable {
      let verbs: [String: String]
      let group: [String: String]
      /// By kind, what `group` says another way when the count is 1 (「Ran 1 command」).
      var groupOne: [String: String]? = nil
      let skillOne: String
      let otherTool: String
      var otherToolOne: String? = nil
      let separator: String
      let thought: String
      let thoughtFor: String
      let failed: String
    }
    /// By tool name: an asset in Assets.xcassets/Icons.
    let icons: [String: String]
    /// By tool name.
    let kinds: [String: Kind]
    let zh: Language
    let en: Language
  }
  /// Nil in a Shared.json written before v1.266: rows show the tool's own name and plain numbers.
  let toolWords: ToolWords?
  let colors: [String: ThemedColor]
  /// By language (`zh`, `en`), then by status.
  let statusLabel: [String: [String: String]]
  let agents: [Agent]
  let branchWords: Words
  let limits: Limits
  let pairing: Pairing
  /// What this app speaks to the Mac (REMOTE_PROTOCOL).
  let `protocol`: Int

  static let data: Shared = {
    guard let url = Bundle.main.url(forResource: "Shared", withExtension: "json"), let bytes = try? Data(contentsOf: url),
      let shared = try? JSONDecoder().decode(Shared.self, from: bytes)
    else { fatalError("Resources/Shared.json is missing or malformed: run the phone-assets test with WAVI_WRITE_PHONE_ASSETS=1") }
    return shared
  }()

  static func agent(_ id: String) -> Agent { data.agents.first { $0.id == id } ?? Agent(id: id, names: [:], mark: false, color: false) }

  static func statusLabel(_ status: String) -> String? { data.statusLabel[AppLanguage.current.rawValue]?[status] }
}

/// The language the app shows: the one iOS picked for it from the bundle's localizations (Settings › Wavi › Language,
/// else the system's order). The Mac is told it in `hello`; what the Mac writes is still in its own language (PRD v1.193).
enum AppLanguage: String, Sendable {
  case zh, en

  /// Chinese of any script or region is `zh`; anything else is `en`.
  init(localization: String?) {
    self = (localization ?? "zh").lowercased().hasPrefix("zh") ? .zh : .en
  }

  static var current: AppLanguage { AppLanguage(localization: Bundle.main.preferredLocalizations.first) }
}
