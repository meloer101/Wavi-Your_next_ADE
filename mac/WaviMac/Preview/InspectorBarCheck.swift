// Debug builds only: `-WaviInspectorBarCheck <out.json>` (with `-WaviPreview` and `-WaviInspector git`) measures the
// right panel's toolbar bar against its block (Figma 174D) and quits (0 when every check passed): for each view, at
// three window widths, the bar is in the toolbar's row (not in the » menu), its sides are on the block's within 1 pt,
// and … ends before it. `-WaviInspectorBarFullScreen YES`: the same in full screen, at the screen's width. It takes no
// picture of the screen.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum InspectorBarCheck {
    static let bar = MenuAnchor.Box()
    static let block = MenuAnchor.Box()

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviInspectorBarCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        Task { @MainActor in
          let results = await run(fullScreen: defaults.bool(forKey: "WaviInspectorBarFullScreen"))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// What is not there: the windows, the open views and whether the block's view was made.
    private static var missing: String {
      let windows = NSApp.windows.map { "\($0.className) visible \($0.isVisible) \($0.frame)" }
      return "block \(block.view != nil), views \(InspectorPanels.shared.bySession), windows \(windows)"
    }

    private static func run(fullScreen: Bool) async -> [Result] {
      guard let window = block.view?.window, let session = InspectorPanels.shared.bySession.keys.first else {
        return [Result(check: "the panel is open", pass: false, detail: missing)]
      }
      if fullScreen {
        NSApp.activate()
        window.toggleFullScreen(nil)
        for _ in 0..<40 where !window.styleMask.contains(.fullScreen) { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(1.5))
        guard window.styleMask.contains(.fullScreen) else {
          return [Result(check: "full screen", pass: false, detail: "the window did not go full screen")]
        }
      }
      var results: [Result] = []
      for width in fullScreen ? [window.frame.width] : [1440, 1200, 960] {
        if !fullScreen {
          var frame = window.frame
          frame.size.width = width
          window.setFrame(frame, display: true)
        }
        for view in InspectorView.allCases {
          InspectorPanels.shared.set(session, view)
          try? await Task.sleep(for: .milliseconds(500))
          results.append(measure("\(view.rawValue) at \(Int(width))"))
        }
      }
      return results
    }

    private static func measure(_ name: String) -> Result {
      guard let bar = onScreen(bar), let block = onScreen(block) else {
        return Result(check: name, pass: false, detail: "bar made \(bar.view != nil), items \(items)")
      }
      let more = onScreen(MoreBarCheck.button)
      let pass =
        abs(bar.minX - block.minX) <= 1 && abs(bar.maxX - block.maxX) <= 1 && more.map { $0.maxX <= bar.minX } == true
      return Result(
        check: name, pass: pass,
        detail: "bar \(bar.minX)–\(bar.maxX), block \(block.minX)–\(block.maxX), … ends \(more?.maxX ?? -1)")
    }

    /// The toolbar's items as laid out, for a failure's detail.
    private static var items: [String] {
      (block.view?.window?.toolbar?.items ?? []).map { item in
        let frame = item.view.map {
          $0.window == nil ? "not in a window \($0.fittingSize)" : "\($0.convert($0.bounds, to: nil))"
        }
        return
          "\(item.itemIdentifier.rawValue.suffix(24)) \(item.isVisible) p\(item.visibilityPriority.rawValue) \(frame ?? "-")"
      }
    }

    private static func onScreen(_ box: MenuAnchor.Box?) -> CGRect? {
      guard let view = box?.view, let window = view.window else { return nil }
      return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
  }
#endif
