// The words of the Git graph's commit card (PRD F17 v1.310): which agent a `Co-Authored-By` person is, and the
// commit's time. Port of `agentOfCoAuthor` and `cardTime` in src/renderer/panels/git/graph-model.ts; the cases of its
// graph-model.test.ts are replayed in GitCardsTests.
import Foundation

public enum GitCards {
  /// The vendors' mail domains (graph-model.ts `VENDOR_DOMAINS`).
  static let vendorDomains: [CliAgent: String] = [
    .claude: "anthropic.com", .codex: "openai.com", .cursor: "cursor.com", .copilot: "github.com",
    .gemini: "google.com", .amp: "ampcode.com",
  ]

  /// Lower-case runs of ASCII letters and digits.
  static func words(_ text: String) -> [String] {
    text.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
  }

  /// The agent a `Co-Authored-By` person is, or nil. An agent signs with its name first (its label or id as whole
  /// words) and no address, a noreply / `[bot]` address or its vendor's domain; a person who happens to be called
  /// Claude, or who works at the vendor, is not one. The vendor's domain with a noreply address alone is enough.
  public static func agentOfCoAuthor(name: String, email: String) -> CliAgent? {
    let nameWords = words(name)
    let lower = email.lowercased()
    let at = lower.firstIndex(of: "@")
    let localPart = at.map { String(lower[..<$0]) } ?? lower
    // `split('@')[1]`: what follows the first @, up to a second one.
    let domain = at.map { String(lower[lower.index(after: $0)...].prefix { $0 != "@" }) } ?? ""
    let noreply = localPart.contains("noreply") || localPart.hasSuffix("[bot]")
    func startsWith(_ list: [String]) -> Bool {
      !list.isEmpty && list.count <= nameWords.count && zip(list, nameWords).allSatisfy { $0 == $1 }
    }
    for id in CliAgent.allCases {
      let vendor = vendorDomains[id] == domain
      if !startsWith(words(id.spec.label)) && !startsWith([id.rawValue]) { continue }
      if email.isEmpty || noreply || vendor { return id }
    }
    for id in CliAgent.allCases where noreply && vendorDomains[id] == domain { return id }
    return nil
  }

  /// `MM-DD HH:mm` in the local time zone, with the year in front when it is not the current one.
  public static func cardTime(_ time: Int, now: Double, calendar: Calendar = .current) -> String {
    let date = Date(timeIntervalSince1970: Double(time))
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    func pad(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
    let day = "\(pad(parts.month))-\(pad(parts.day)) \(pad(parts.hour)):\(pad(parts.minute))"
    let thisYear = calendar.component(.year, from: Date(timeIntervalSince1970: now))
    return parts.year == thisYear ? day : "\(parts.year ?? 0)-\(day)"
  }
}
