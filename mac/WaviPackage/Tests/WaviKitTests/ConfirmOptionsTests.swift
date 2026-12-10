// Replays Vectors/confirm.json (src/main/confirm.vectors.test.ts): the limits a confirmation request is held to, and
// the sheet's buttons in both languages.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("confirm", as: JSONValue.self).expandingRuns

private func options(_ value: JSONValue?) -> ConfirmOptions {
  ConfirmOptions(
    message: value?["message"]?.string ?? "", detail: value?["detail"]?.string,
    confirmLabel: value?["confirmLabel"]?.string ?? "", cancelLabel: value?["cancelLabel"]?.string,
    destructive: value?["destructive"]?.bool)
}

@Test func requestsMatchTheTS() {
  for item in vectors["parse"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let raw = OrderedJSON.parse(item["raw"]?.string ?? "")
    do {
      let out = try ConfirmOptions.parse(raw)
      #expect(item["error"] == nil, "\(name)")
      #expect(out == options(item["out"]), "\(name)")
    } catch {
      #expect("\(error)" == item["error"]?.string, "\(name)")
    }
  }
}

@Test(arguments: [Lang.zh, .en]) func sheetsMatchTheTS(lang: Lang) {
  for item in vectors["sheets"]?[lang == .zh ? "zh" : "en"]?.array ?? [] {
    let sheet = options(item["options"])
    #expect(sheet.buttons(lang) == item["buttons"]?.array?.compactMap(\.string))
    #expect(Double(sheet.defaultButton) == item["defaultId"]?.number)
    #expect(Double(ConfirmOptions.cancelButton) == item["cancelId"]?.number)
  }
}
