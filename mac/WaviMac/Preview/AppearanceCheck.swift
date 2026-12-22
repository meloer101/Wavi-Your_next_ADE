// Debug builds only: `-WaviAppearanceCheck <out.json>` (with `-WaviProfile <dir>`: it adds a project to that profile's
// workspace and starts a terminal in its daemon) checks that 设置 · 外观 takes effect (ROADMAP N4 P4), then quits (0
// when every check passed). It changes the app's `appearance.*` defaults the way the pane does and puts the values it
// found back before it quits.
// - Pure: the Chinese font menu's groups; 行高's 0.05 steps; the preview's rows; the chat's size, 行高 and column; 对话's fonts (English family,
//   Chinese cascade, system font when empty or missing).
// - A terminal in a window of its own: 字号, 英文字体, 中文字体, 连字 and 行高 reach it at once (cell, rows, family,
//   cascade); ⌘+ steps from the new size; 读屏模式 puts it in the accessibility tree with its screen as the value.
// - 界面语言: English and back at once, for the catalog's strings and the menu bar.
// `-WaviAppearanceShots <dir>`: 设置 · 外观 drawn off screen in both appearances, and once more in English (141A).
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum AppearanceCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static let keys = [
      "appearance.latinFont", "appearance.cjkFont", "appearance.fontSize", "appearance.lineHeight",
      "appearance.ligatures", "appearance.screenReader", AppLang.key, ChatSize.key, ChatLineHeight.key,
      AppIconStyle.key,
    ]

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviAppearanceCheck") else { return }
      let shots = defaults.string(forKey: "WaviAppearanceShots")
      let found = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
      for key in keys { defaults.removeObject(forKey: key) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = pure()
          results += icons(defaults)
          if let shots { shoot(shots, "141A") }
          results += await live(store, terminals)
          results += await language(shots)
          for key in keys {
            if let value = found[key] ?? nil {
              defaults.set(value, forKey: key)
            } else {
              defaults.removeObject(forKey: key)
            }
          }
          _ = await wait(seconds: 3) { AppLang.lang == Lang.resolve(.system, preferred: Locale.preferredLanguages) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: App icon

    private static func icons(_ defaults: UserDefaults) -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let missing = AppIconStyle.allCases.filter { $0.image == nil }.map(\.rawValue)
      check("every App 图标 has its picture", missing.isEmpty, "missing \(missing)")

      let fresh = AppIconStyle.stored(defaults)
      defaults.set("teal", forKey: AppIconStyle.key)
      let unknown = AppIconStyle.stored(defaults)
      defaults.set("neon", forKey: AppIconStyle.key)
      let kept = AppIconStyle.stored(defaults)
      check(
        "the stored App 图标 is read back; nothing or an unknown value is 落日",
        [fresh, unknown, kept] == [.sunset, .sunset, .neon], "\([fresh, unknown, kept].map(\.rawValue))")

      let dock = { NSApp.applicationIconImage?.tiffRepresentation }
      AppIconStyle.sunset.apply()
      let bundled = dock()
      AppIconStyle.aurora.apply()
      let chosen = dock()
      AppIconStyle.sunset.apply()
      check(
        "choosing an App 图标 changes the Dock's picture and 落日 gives the bundle's back",
        chosen != bundled && dock() == bundled, "changed \(chosen != bundled), restored \(dock() == bundled)")
      defaults.removeObject(forKey: AppIconStyle.key)
      return results
    }

    // MARK: Pure

    private static func pure() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let families = [
        "PingFang SC", "Songti SC", "PingFang TC", "Hiragino Sans", "Apple SD Gothic Neo", "Sarasa Mono SC", "思源黑体 TC",
        "Some Font",
      ]
      let groups = FontLists.grouped(families).map { "\($0.group): \($0.families.joined(separator: ", "))" }
      check(
        "中文字体 is grouped 简体中文 / 繁体中文 / 日文 / 韩文 / 其他 by the family's name, each keeping its order (141B)",
        groups == [
          "simplified: PingFang SC, Songti SC, Sarasa Mono SC", "traditional: PingFang TC, 思源黑体 TC",
          "japanese: Hiragino Sans", "korean: Apple SD Gothic Neo", "other: Some Font",
        ], "\(groups)")

      let steps = AppearancePane.lineHeights(current: 1.2)
      let between = AppearancePane.lineHeights(current: 1.54)
      check(
        "行高 offers 1.0–2.2 in steps of 0.05 and keeps a value between two steps (PRD v1.328)",
        [steps[0], steps[1], steps.last ?? 0] == [1, 1.05, 2.2] && steps.count == 25
          && Array(between[10...12]) == [1.5, 1.54, 1.55]
          && [1, 1.05, 1.2].map(AppearancePane.number) == ["1.0", "1.05", "1.2"],
        "first \(steps.prefix(2)), last \(steps.last ?? 0), count \(steps.count), around 1.54 \(between[10...12])")

      let rows = [PreviewSample.rows(columns: 80), PreviewSample.rows(columns: 30)]
      let fallback = TerminalAppearance.stored()
      var tall = fallback
      tall.lineHeight = 1.5
      let host = TerminalPreviewHost()
      let heights = [host.height(forWidth: 560, fallback), host.height(forWidth: 560, tall)]
      check(
        "the preview is as tall as its 12 sample rows, more when narrow lines wrap, taller with a bigger 行高",
        rows[0] == 12 && rows[1] > 12 && heights[1] > heights[0] * 1.4, "rows \(rows), heights \(heights)")

      // 连字, on a family that has ligatures (Menlo and SF Mono have none): `->` and `!=` drawn as their ligature
      // glyphs only when it is on.
      let ligatureFamilies = ["JetBrains Mono", "JetBrainsMono Nerd Font Mono", "Fira Code", "Cascadia Code"]
      if let family = ligatureFamilies.first(where: { NSFontManager.shared.availableFontFamilies.contains($0) }) {
        var on = fallback
        on.latinFont = family
        on.ligatures = true
        var off = on
        off.ligatures = false
        func glyphs(_ appearance: TerminalAppearance) -> [CGGlyph] {
          let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: "a->b != c", attributes: [.font: appearance.font(size: 13)]))
          return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).flatMap { run -> [CGGlyph] in
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            return glyphs
          }
        }
        check(
          "连字 off draws `->` and `!=` as their plain characters, on as the font's ligatures (\(family))",
          glyphs(on) != glyphs(off), "on \(glyphs(on)), off \(glyphs(off))")
      } else {
        check("连字 (not checked: none of \(ligatureFamilies) is installed)", true, "")
      }

      // 对话's 英文字体 / 中文字体 (149): Latin in the English family, Chinese in the Chinese one; an empty or missing
      // English family is the system font at the chosen weight, and the defaults are the system font itself.
      func runFamilies(_ font: NSFont) -> [String] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Aa 中文", attributes: [.font: font]))
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
          ((CTRunGetAttributes(run) as? [NSAttributedString.Key: Any])?[.font] as? NSFont)?.familyName
        }
      }
      let systemFamily = NSFont.systemFont(ofSize: 13).familyName ?? ""
      let medium = NSFont.systemFont(ofSize: 13, weight: .medium)
      let pair = ChatTypeface.nsFont(latin: "Georgia", cjk: "Songti SC", size: 13, weight: .regular)
      let defaults = ChatTypeface.nsFont(
        latin: ChatTypeface.defaultLatin, cjk: ChatTypeface.defaultCJK, size: 13, weight: .medium)
      let systemSongti = ChatTypeface.nsFont(latin: "", cjk: "Songti SC", size: 13, weight: .medium)
      let missing = ChatTypeface.nsFont(latin: "Some Font", cjk: "Some Font", size: 13, weight: .regular)
      check(
        "对话's 英文字体 draws Latin and 中文字体 Chinese; the defaults are the system font itself; empty or missing is "
          + "the system font at the chosen 字重",
        runFamilies(pair).first == "Georgia" && runFamilies(pair).last == "Songti SC" && defaults == medium
          && systemSongti.familyName == systemFamily && runFamilies(systemSongti).last == "Songti SC"
          && NSFontManager.shared.weight(of: systemSongti) == NSFontManager.shared.weight(of: medium)
          && missing.familyName == systemFamily,
        "Georgia + Songti SC \(runFamilies(pair)), defaults \(defaults.fontName) (\(medium.fontName)), "
          + "system + Songti SC \(runFamilies(systemSongti)) weight \(NSFontManager.shared.weight(of: systemSongti)), "
          + "missing \(missing.familyName ?? "nil")")

      let composer = ComposerTextView()
      composer.apply(weight: 400, size: 16)
      check(
        "对话字号 13 draws 138A2's 13 pt on 19 pt lines, 16 draws 16 pt in the composer too; 对话宽度 窄 680 (600 with the panel), 中 960, 宽 1280, 铺满 all",
        ChatSize.points(13) == 13 && ChatSize.lineHeight(13) == 19 && composer.font?.pointSize == 16
          && [
            ChatColumn.width(.narrow, inspectorOpen: false), ChatColumn.width(.narrow, inspectorOpen: true),
            ChatColumn.width(.medium, inspectorOpen: false), ChatColumn.width(.wide, inspectorOpen: true),
          ] == [680, 600, 960, 1280] && ChatColumn.width(.full, inspectorOpen: false) == .infinity,
        "13: \(ChatSize.points(13)) on \(ChatSize.lineHeight(13)), composer at 16: \(composer.font?.pointSize ?? 0)")

      let lines = [1.65, 2.0, 1.0, 9].map { ChatType.bodyLine(14, $0) }
      let gaps = [1.65, 2.0, 1.0].map { ChatFont.bodySpacing(14, $0) }
      check(
        "对话 · 行高 at 14: the agent's lines 23 by default, 28 at 2.0, 14 at 1.0, 23 out of range; the user's gaps 3, 8, 0",
        lines == [23, 28, 14, 23] && gaps == [3, 8, 0], "lines \(lines), gaps \(gaps)")
      return results
    }

    // MARK: Live

    private static func live(_ store: WorkspaceStore, _ terminals: Terminals) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 20) {
        if case .ready = terminals.phase { return store.loaded }
        return false
      }
      guard case .ready(let daemon) = terminals.phase else {
        return [Result(check: "live", pass: false, detail: "phase \(terminals.phase), loaded \(store.loaded)")]
      }
      let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-appearance-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      guard let project = store.addProject(folder),
        let shell = store.create(NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil))
      else { return [Result(check: "live", pass: false, detail: "could not add a project and its session")] }
      await store.prepare(shell)
      guard let spawn = store.spawnRequest(shell) else {
        return [Result(check: "live", pass: false, detail: "no launch for the terminal")]
      }
      let window = NSWindow(
        contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 500), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: TerminalPane(session: shell, request: spawn, takesFocus: false).environment(terminals))
      window.orderBack(nil)
      _ = await wait(seconds: 10) {
        if case .running = daemon.terminal(shell).state { return true }
        return false
      }
      let defaults = UserDefaults.standard
      // The default English font is the JetBrains Mono the app bundles (Fonts/), whatever is installed: the terminal,
      // the preview and the menu's first item.
      func file(_ font: NSFont?) -> String {
        guard let font else { return "none" }
        return (CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL)?.path ?? "none"
      }
      let resources = Bundle.main.resourceURL?.path ?? "?"
      let preview = TerminalPreviewHost()
      preview.show(TerminalAppearance.stored())
      let installed = ["/Library/Fonts", NSHomeDirectory() + "/Library/Fonts"].flatMap { dir in
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter {
          $0.hasPrefix("JetBrainsMono-") || $0.hasPrefix("JetBrainsMono[")
        }
      }
      let menu = await FontLists.load().latin
      let drawn = [terminalProbe(shell)?.font, preview.font]
      check(
        "the default English font is the bundled JetBrains Mono: the terminal and the preview draw it from the app's "
          + "Fonts, and it is the menu's first item, once",
        TerminalAppearance.bundledRegistered
          && drawn.allSatisfy { $0?.familyName == "JetBrains Mono" && file($0).hasPrefix(resources) }
          && menu.first == "JetBrains Mono Variable" && !menu.contains("JetBrains Mono"),
        "registered \(TerminalAppearance.bundledRegistered); terminal \(drawn[0]?.familyName ?? "nil") \(file(drawn[0])), preview \(drawn[1]?.familyName ?? "nil") "
          + "\(file(drawn[1])); menu starts \(menu.prefix(3)); plain JetBrains Mono files installed: \(installed)")
      let before = (size: terminalFontSize(shell), columns: terminalColumns(shell), rows: terminalRows(shell))

      defaults.set(16.0, forKey: "appearance.fontSize")
      let sized = await wait(seconds: 3) { terminalFontSize(shell) == 16 }
      let bigger = (columns: terminalColumns(shell), rows: terminalRows(shell))
      TerminalZoom.step(shell, .bigger)
      let zoomed = terminalFontSize(shell)
      TerminalZoom.step(shell, .reset)
      check(
        "字号 reaches the terminal at once (fewer columns and rows); ⌘+ steps from it and ⌘0 comes back to it",
        before.size == 12 && sized && (bigger.columns ?? 0) < (before.columns ?? 0) && zoomed == 17
          && terminalFontSize(shell) == 16,
        "before \(before), 16 \(sized) \(bigger), ⌘+ \(zoomed ?? 0), ⌘0 \(terminalFontSize(shell) ?? 0)")

      defaults.set("Menlo", forKey: "appearance.latinFont")
      defaults.set("Songti SC", forKey: "appearance.cjkFont")
      let family = await wait(seconds: 3) { terminalFont(shell)?.family == "Menlo" }
      let font = terminalFont(shell)
      check(
        "英文字体 and 中文字体 reach it: the family, then the Chinese one, then PingFang SC",
        family && font?.cascade == ["Songti SC", "PingFang SC"], "\(String(describing: font))")

      let rowsBefore = terminalRows(shell) ?? 0
      defaults.set(1.5, forKey: "appearance.lineHeight")
      let taller = await wait(seconds: 3) { (terminalRows(shell) ?? 0) < rowsBefore }
      let rowsAfter = terminalRows(shell) ?? 0
      check(
        "行高 1.5 makes every row about half as tall again (fewer rows in the same height)",
        taller && Double(rowsAfter) <= Double(rowsBefore) / 1.4 + 1, "rows \(rowsBefore) → \(rowsAfter)")

      let off = terminalAccessibility(shell)
      daemon.terminal(shell).write("printf 'READ%s\\n' -ME-ALOUD\r")
      defaults.set(true, forKey: "appearance.screenReader")
      let read = await wait(seconds: 5) { terminalAccessibility(shell)?.value.contains("READ-ME-ALOUD") == true }
      let on = terminalAccessibility(shell)
      check(
        "读屏模式 puts the terminal in the accessibility tree as a text area holding the screen; off, it stays out",
        off?.element == false && read && on?.element == true && on?.role == .textArea,
        "off \(String(describing: off?.element)), on \(String(describing: on?.element)) \(String(describing: on?.role))"
      )

      window.close()
      store.remove([shell])
      await store.flush()
      return results
    }

    // MARK: Language

    private static func language(_ shots: String?) async -> [Result] {
      let defaults = UserDefaults.standard
      defaults.set("en", forKey: AppLang.key)
      let english = await wait(seconds: 3) { AppLang.lang == .en }
      let word = String(ui: "新建会话")
      // The menu bar is rebuilt from the commands on the next update.
      let menus = await wait(seconds: 5) { menuTitles().contains("New Session") }
      let titles = menuTitles()
      if let shots { shoot(shots, "141A-en") }
      defaults.set("zh", forKey: AppLang.key)
      let chinese = await wait(seconds: 3) { AppLang.lang == .zh }
      let back = await wait(seconds: 5) { menuTitles().contains("新建会话") }
      // Read now: the steps below end on 跟随系统, which is English on an English Mac.
      let wordBack = String(ui: "新建会话")

      // A language picked for the app in System Settings (its own AppleLanguages) comes back on 跟随系统.
      let domain = Bundle.main.bundleIdentifier ?? ""
      func own() -> [String]? { defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String] }
      // 跟随系统 first takes back what the 中文 above wrote; what is left is the app's own.
      defaults.removeObject(forKey: AppLang.key)
      let found = own()
      defaults.set(["ja"], forKey: "AppleLanguages")
      defaults.set("en", forKey: AppLang.key)
      let wrote = await wait(seconds: 2) { own() == ["en"] }
      defaults.removeObject(forKey: AppLang.key)
      let kept = await wait(seconds: 2) { own() == ["ja"] }
      if let found {
        defaults.set(found, forKey: "AppleLanguages")
      } else {
        defaults.removeObject(forKey: "AppleLanguages")
      }
      return [
        Result(
          check: "English writes the app's AppleLanguages; 跟随系统 puts back the one System Settings had set (ja)",
          pass: wrote && kept, detail: "wrote \(wrote), kept \(kept), now \(String(describing: own()))"),
        Result(
          check: "界面语言 English switches the app's text and its menus at once, 中文 switches them back",
          pass: english && word == "New Session" && menus && titles.contains("Sessions") && chinese && back
            && wordBack == "新建会话",
          detail: "en \(english) \(word), menus \(menus) \(titles.filter { !$0.isEmpty }), zh \(chinese), "
            + "menus back \(back), zh text \(wordBack)"),
      ]
    }

    private static func menuTitles() -> [String] {
      var titles: [String] = []
      func walk(_ menu: NSMenu) {
        // As when the menu opens: AppKit asks for its items then.
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for item in menu.items {
          titles.append(item.title)
          if let sub = item.submenu { walk(sub) }
        }
      }
      if let main = NSApp.mainMenu { walk(main) }
      return titles
    }

    // MARK: Shots

    /// `<dir>/<name>-light.png` and `-dark.png`: 设置 · 外观 drawn off screen, as the settings window lays it out.
    private static func shoot(_ dir: String, _ name: String) {
      let size = NSSize(width: 680, height: 900)
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: ScrollView {
            AppearancePane()
              .padding(.horizontal, 28)
              .padding(.top, 18)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .background(Color(nsColor: .sessionColumn))
          .environment(\.locale, AppLang.locale(AppLang.lang))
          .frame(width: size.width, height: size.height))
        let window = NSWindow(
          contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")))
        window.close()
      }
    }

    private static func wait(seconds: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }
  }

#endif
