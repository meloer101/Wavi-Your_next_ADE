// Checks the rules against Vectors/browser-rules.json (once written by the TS, kept by hand since 2026-12-22): which URLs load, the address
// field, page scopes, pop-ups, `wavi-file:` addresses and their Content-Type / Range / request rules, the remembered
// pages, the worktree id and the port tags.
import Foundation
import Testing

@testable import WaviKit

private let v = Vectors.load("browser-rules", as: JSONValue.self)

private func list(_ name: String, in value: JSONValue? = v) -> [JSONValue] { value?[name]?.array ?? [] }

private func int(_ value: JSONValue?) -> Int? { value?.number.map { Int($0) } }

@Suite struct BrowserRulesTests {
  // Swift only: the native app's tabs (PRD v1.359) next to the Electron version's `url` / `mobile`.
  @Test func rememberedTabsComeBackOnlyWhenTheyAgreeWithTheAddress() {
    func read(_ entry: String) -> BrowserRules.RememberedPage? {
      BrowserRules.sanitizeRemembered(OrderedJSON.parse("{\"/w\": \(entry)}")).first?.page
    }
    let a = "http://localhost:5173/"
    let b = "http://localhost:6006/"
    #expect(
      read("{\"url\": \"\(b)\", \"mobile\": true, \"tabs\": [\"\(a)\", \"\(b)\"], \"current\": 1}")
        == BrowserRules.RememberedPage(url: b, viewport: .init(device: .iPhoneSE), tabs: [a, b], current: 1))
    // Written by the Electron version: no tabs, or tabs that no longer hold its address.
    #expect(read("{\"url\": \"\(a)\"}") == BrowserRules.RememberedPage(url: a, viewport: nil, tabs: [a], current: 0))
    #expect(read("{\"url\": \"\(a)\", \"tabs\": [\"\(a)\", \"\(b)\"], \"current\": 1}")?.tabs == [a])
    // Damaged: an index out of range, a fraction, a tab that is not an allowed address.
    #expect(read("{\"url\": \"\(a)\", \"tabs\": [\"\(a)\"], \"current\": 3}")?.tabs == [a])
    #expect(read("{\"url\": \"\(a)\", \"tabs\": [\"\(a)\"], \"current\": 0.5}")?.current == 0)
    #expect(read("{\"url\": \"\(a)\", \"tabs\": [\"\(a)\", \"file:///etc\"], \"current\": 0}")?.tabs == [a])
  }

  // Swift only: the device menu's devices next to Electron's phone toggle (PRD v1.359 ③).
  @Test func aRememberedDeviceComesBackAndElectronsPhoneIsTheIPhoneSE() {
    func read(_ entry: String) -> BrowserRules.Viewport? {
      BrowserRules.sanitizeRemembered(OrderedJSON.parse("{\"/w\": \(entry)}")).first?.page.viewport
    }
    let url = "\"url\": \"http://localhost:5173/\""
    #expect(
      read("{\(url), \"mobile\": true, \"device\": \"ipad-mini\", \"landscape\": true}")
        == .init(device: .iPadMini, landscape: true))
    #expect(read("{\(url), \"mobile\": true}") == .init(device: .iPhoneSE))
    #expect(read("{\(url), \"mobile\": true, \"device\": \"pixel\"}") == .init(device: .iPhoneSE))
    #expect(read("{\(url), \"mobile\": false, \"device\": \"ipad-mini\"}") == nil)
    #expect(BrowserRules.Viewport(device: .iPhone17Pro, landscape: true).width == 874)
    #expect(BrowserRules.mobileLayoutWidth("width=device-width", deviceWidth: 744) == 744)
    #expect(BrowserRules.mobileLayoutWidth(nil, deviceWidth: 744) == 980)
  }

  // Swift only: the phone viewport's layout width (Chromium's mobile emulation in the Electron version).
  @Test func aPhoneLaysAPageOutByItsViewportMeta() {
    #expect(BrowserRules.mobileLayoutWidth(nil, deviceWidth: 375) == 980)
    #expect(BrowserRules.mobileLayoutWidth("", deviceWidth: 375) == 980)
    #expect(BrowserRules.mobileLayoutWidth("user-scalable=no", deviceWidth: 375) == 980)
    #expect(BrowserRules.mobileLayoutWidth("width=device-width, initial-scale=1", deviceWidth: 375) == 375)
    #expect(BrowserRules.mobileLayoutWidth(" Width = Device-Width ", deviceWidth: 375) == 375)
    #expect(BrowserRules.mobileLayoutWidth("initial-scale=1.0", deviceWidth: 375) == 375)
    #expect(BrowserRules.mobileLayoutWidth("width=600", deviceWidth: 375) == 600)
    #expect(BrowserRules.mobileLayoutWidth("width=1024; initial-scale=1", deviceWidth: 375) == 1024)
    #expect(BrowserRules.mobileLayoutWidth("width=20", deviceWidth: 375) == 100)
    #expect(BrowserRules.mobileLayoutWidth("width=99999", deviceWidth: 375) == 10000)
    #expect(BrowserRules.mobileLayoutWidth("width=wide", deviceWidth: 375) == 980)
  }

  // Swift only (review fixes): a request WebKit names no page for is not the main frame; a symlink's target that is a
  // dotfile is not served.
  @Test func aRequestWithoutItsPageIsNotTheMainFrame() {
    let file = "wavi-file://abc/site/index.html"
    #expect(BrowserRules.isMainFrame(url: file, mainDocument: file))
    #expect(!BrowserRules.isMainFrame(url: file, mainDocument: "http://127.0.0.1:5173/"))
    #expect(!BrowserRules.isMainFrame(url: file, mainDocument: nil))
  }

  @Test func aSymlinkToADotfileResolvesToOne() {
    let root = "/Users/x/.tr/worktrees/site/a"
    #expect(BrowserRules.resolvesToDotfile(realRoot: root, real: root + "/.env"))
    #expect(BrowserRules.resolvesToDotfile(realRoot: root, real: root + "/.git/config"))
    #expect(BrowserRules.resolvesToDotfile(realRoot: root, real: root + "/site/.secret/key"))
    #expect(!BrowserRules.resolvesToDotfile(realRoot: root, real: root + "/site/a.txt"))
    #expect(!BrowserRules.resolvesToDotfile(realRoot: root, real: root))
    #expect(BrowserRules.resolvesToDotfile(realRoot: root, real: "/etc/hosts"))
  }

  @Test func urlRulesMatchTheTS() {
    let cases = list("urls")
    #expect(cases.count == 74)
    for item in cases {
      let url = item["url"]?.string ?? ""
      #expect(BrowserRules.isAllowedUrl(url) == (item["allowed"] == .bool(true)), "allowed \(url)")
      #expect(BrowserRules.isFileUrl(url) == (item["file"] == .bool(true)), "file \(url)")
      let split = BrowserRules.splitUrl(url)
      #expect(split.host == item["split"]?["host"]?.string, "split host \(url)")
      #expect(split.path == item["split"]?["path"]?.string, "split path \(url)")
      #expect(BrowserRules.pageScope(url).rawValue == item["scope"]?.string, "scope \(url)")
      #expect(BrowserRules.openableUrl(url) == item["openable"]?.string, "openable \(url)")
      let address = BrowserRules.parseFileAddress(url)
      #expect(address?.id == item["fileAddress"]?["id"]?.string, "file id \(url)")
      #expect(address?.path == item["fileAddress"]?["path"]?.string, "file path \(url)")
    }
  }

  @Test func addressesParseAsTheTSParsesThem() {
    for (key, lang) in [("zh", Lang.zh), ("en", Lang.en)] {
      let cases = list("parseAddress", in: v[key])
      #expect(cases.count == 37)
      for item in cases {
        let input = item["input"]?.string ?? ""
        let out = item["out"]
        let expected: BrowserRules.Address =
          out?["ok"] == .bool(true)
          ? .url(out?["url"]?.string ?? "") : .error(out?["error"]?.string ?? "")
        #expect(BrowserRules.parseAddress(input, lang: lang) == expected, "\(key) \(input.prefix(40))")
      }
    }
  }

  @Test func theAddressFieldSearchesWhatIsNoAddress() {
    func url(_ text: String) -> String? {
      if case .url(let url) = BrowserRules.addressOrSearch(text, lang: .en) { return url }
      return nil
    }
    let search = "https://www.google.com/search?q="
    #expect(url("youtube") == search + "youtube")
    #expect(url(" swift url session ") == search + "swift%20url%20session")
    #expect(url("error: no such file") == search + "error%3A%20no%20such%20file")
    #expect(url("天气") == search + "%E5%A4%A9%E6%B0%94")
    #expect(url("123456") == search + "123456")
    #expect(url("what?") == search + "what%3F")
    for words in ["node.js是什么", "TCP/IP协议", "Error: fetch https://x failed"] {
      #expect(url(words)?.hasPrefix(search) == true, "\(words)")
    }
    // Addresses stay addresses.
    #expect(url("localhost") == "http://localhost/")
    #expect(url("5173") == "http://localhost:5173/")
    #expect(url("youtube.com") == "https://youtube.com/")
    #expect(url("nas/photos") == "https://nas/photos")
    #expect(url("nas:8080") == "https://nas:8080/")
    #expect(url("[::1]:3000") == "http://[::1]:3000/")
    #expect(url("中文.com") == "https://xn--fiq228c.com/")
    #expect(url("example.com/中文") == "https://example.com/%E4%B8%AD%E6%96%87")
    // Refused ones stay refused.
    for text in ["", "99999", "javascript:alert(1)", "file:///etc/passwd", "http://a b"] { #expect(url(text) == nil) }
  }

  @Test func aPopupOpenedEmptyAfterAPressKeepsItsWindow() {
    for url in ["", "about:blank"] {
      func decide(_ input: Double) -> BrowserRules.PopupDecision {
        BrowserRules.decidePopup(
          url: url, pageUrl: "https://a.com/", disposition: "foreground-tab", lastInputAt: input, lastExternalAt: 0,
          now: 5000)
      }
      #expect(decide(4500) == .window)
      #expect(decide(0) == .blocked)
    }
  }

  @Test func loopbackHostsMatchTheTS() {
    for item in list("loopback") {
      let host = item["hostname"]?.string ?? ""
      #expect(BrowserRules.isLoopbackHost(host) == (item["out"] == .bool(true)), "\(host)")
    }
  }

  @Test func pathsAndFileUrlsMatchTheTS() {
    for item in list("paths") {
      let path = item["path"]?.string ?? ""
      #expect(BrowserRules.isHtmlFile(path) == (item["html"] == .bool(true)), "html \(path)")
      #expect(BrowserRules.mimeOf(path) == item["mime"]?.string, "mime \(path)")
    }
    for item in list("fileUrl") {
      #expect(
        BrowserRules.fileUrl(worktreeId: item["id"]?.string ?? "", relativePath: item["path"]?.string ?? "")
          == item["out"]?.string)
    }
    for item in list("inside") {
      #expect(
        BrowserRules.isInside(root: item["root"]?.string ?? "", target: item["target"]?.string ?? "")
          == (item["out"] == .bool(true)))
    }
    for item in list("worktreeKey") {
      #expect(BrowserRules.worktreeKey(item["worktree"]?.string ?? "") == item["out"]?.string)
    }
  }

  @Test func rangesAndRequestsMatchTheTS() {
    let ranges = list("ranges")
    #expect(ranges.count == 17)
    for item in ranges {
      let header = item["header"]?.string
      let size = int(item["size"]) ?? 0
      let expected: BrowserRules.ByteRange? =
        switch item["out"] {
        case .string("unsatisfiable")?: .unsatisfiable
        case .object(let o)?: .bytes(start: int(o["start"]) ?? -1, end: int(o["end"]) ?? -1)
        default: nil
        }
      #expect(BrowserRules.parseRange(header, size: size) == expected, "\(header ?? "nil") / \(size)")
    }
    for item in list("requests") {
      let allowed = BrowserRules.fileRequestAllowed(
        mainFrame: item["resourceType"]?.string == "mainFrame", url: item["url"]?.string ?? "",
        initiatorUrl: item["initiator"]?.string)
      #expect(allowed == (item["out"] == .bool(true)), "\(item["url"]?.string ?? "")")
    }
  }

  @Test func popupsMatchTheTS() {
    for item in list("popups") {
      let i = item["input"]
      let decision = BrowserRules.decidePopup(
        url: i?["url"]?.string ?? "", pageUrl: i?["pageUrl"]?.string ?? "", disposition: i?["disposition"]?.string,
        lastInputAt: i?["lastInputAt"]?.number ?? 0, lastExternalAt: i?["lastExternalAt"]?.number ?? 0,
        now: i?["now"]?.number ?? 0)
      #expect(decision.rawValue == item["out"]?.string, "\(i?["url"]?.string ?? "")")
    }
  }

  @Test func rememberedPagesAreSanitizedAsTheTSDoes() throws {
    // JSONValue's objects are unordered: read each input again in its written order.
    let url = try #require(
      Bundle.module.url(forResource: "browser-rules", withExtension: "json", subdirectory: "Vectors"))
    let ordered = OrderedJSON.parse(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    let cases = ordered?["remembered"]?.array ?? []
    #expect(cases.count == 5)
    for item in cases {
      let out = BrowserRules.sanitizeRemembered(item["input"]).map {
        "\($0.worktree) \($0.page.url) \($0.page.mobile)"
      }
      let expected = (item["out"]?.array ?? []).map {
        "\($0["worktree"]?.string ?? "") \($0["url"]?.string ?? "") \($0["mobile"] == .bool(true))"
      }
      #expect(out == expected)
    }
  }
}
