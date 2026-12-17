// Debug builds only: `-WaviSnapshot <path.png>` brings the main window (the settings window while it is open) forward,
// writes it with any sheet or glass menu on it, as the window server composites it, to a PNG and quits (`-WaviSnapshotDark <path>`:
// then once more in dark). Screenshots for the Figma comparison without Screen Recording permission or
// clicks: an app may always capture its own windows. `-WaviKeys down,down,up` first sends those keys to the window
// from inside the app (no system-wide input), to check keyboard navigation; `panel` is ⇧⌘B, `sidebar` ⌃⌘S. `-WaviType 'ls\n'` then
// types that text into the focused view the same way (through its text input, so no input method gets in between), and
// `-WaviMark 'zhong'` leaves that text marked, as an input method does while it composes. `-WaviAttach <file>` focuses the
// session's composer and gives it that file, as a paste of it would.
#if DEBUG
  import AppKit

  enum WindowSnapshot {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// Schedules the snapshot when the launch arguments ask for one.
    @MainActor
    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviSnapshot") else { return }
      let keys = defaults.string(forKey: "WaviKeys")?.split(separator: ",").map(String.init) ?? []
      let typed = defaults.string(forKey: "WaviType")?.replacingOccurrences(of: "\\n", with: "\r") ?? ""
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        guard let window = shotWindow else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
      }
      // Spaced like typing, so each key sees the selection the one before it left.
      for (index, key) in keys.enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2 + 0.2 * Double(index)) { press(key) }
      }
      let marked = defaults.string(forKey: "WaviMark") ?? ""
      if let file = defaults.string(forKey: "WaviAttach") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2 + 0.2 * Double(keys.count)) { attach(file) }
      }
      let typedAt = 2 + 0.2 * Double(keys.count)
      if !typed.isEmpty {
        DispatchQueue.main.asyncAfter(deadline: .now() + typedAt) { type(typed) }
      }
      if !marked.isEmpty {
        DispatchQueue.main.asyncAfter(deadline: .now() + typedAt + 1.5) { mark(marked) }
      }
      let dark = defaults.string(forKey: "WaviSnapshotDark")
      DispatchQueue.main.asyncAfter(deadline: .now() + typedAt + (typed.isEmpty && marked.isEmpty ? 1 : 2.5)) {
        // 2: the window is not key (another app kept the focus), so it would be drawn inactive; the caller retries.
        // `-WaviSnapshotInactive YES` shoots it anyway: the system may refuse a background launch the focus while
        // someone is using the screen, and the batch must not wait for it.
        let inactiveOK = defaults.bool(forKey: "WaviSnapshotInactive")
        guard inactiveOK || shotWindow?.isKeyWindow == true || mainWindow?.attachedSheet?.isKeyWindow == true
        else { exit(2) }
        guard write(to: URL(fileURLWithPath: path)) else { exit(1) }
        guard let dark else { exit(0) }
        // `-WaviSnapshotDark <path.png>`: the same screen again in dark, from the same launch (one launch per screen
        // for both looks, so a batch takes the focus half as often).
        AppTheme.apply(NSAppearance(named: .darkAqua))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
          exit(write(to: URL(fileURLWithPath: dark)) ? 0 : 1)
        }
      }
    }

    @MainActor
    private static var mainWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix("settings") != true }
    }

    /// The window shot: the settings window while it is open (138N), otherwise the main window.
    @MainActor
    private static var shotWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) == true } ?? mainWindow
    }

    /// One key, down and up, delivered through the app's own event queue to the key window.
    @MainActor
    private static func press(_ key: String) {
      let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
      let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
      let keys: [String: (code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags)] = [
        "up": (126, up, [.numericPad, .function]), "down": (125, down, [.numericPad, .function]),
        "panel": (11, "b", [.command, .shift]), "sidebar": (1, "s", [.command, .control]),
      ]
      guard let key = keys[key], let window = mainWindow else { return }
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: key.modifiers, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: key.characters,
          charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)
        {
          NSApp.sendEvent(event)
        }
      }
    }

    /// Text through the focused view's text input, as an input method would deliver it.
    @MainActor
    private static func type(_ text: String) {
      guard let client = mainWindow?.firstResponder as? NSTextInputClient else { return }
      client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// A file into the focused composer, as a paste or drop of it would.
    @MainActor
    private static func attach(_ path: String) {
      guard let window = mainWindow, let editor = composer(in: window.contentView) else { return }
      window.makeFirstResponder(editor)
      editor.actions.attach([AttachmentState(path: path)])
    }

    @MainActor
    private static func composer(in view: NSView?) -> ComposerTextView? {
      guard let view else { return nil }
      if let editor = view as? ComposerTextView { return editor }
      return view.subviews.lazy.compactMap { composer(in: $0) }.first
    }

    /// Text the focused view's input method is still composing.
    @MainActor
    private static func mark(_ text: String) {
      guard let client = mainWindow?.firstResponder as? NSTextInputClient else { return }
      let end = NSRange(location: text.utf16.count, length: 0)
      client.setMarkedText(text, selectedRange: end, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// One of this app's windows as the window server composites it, at the screen's resolution; nil when the system
    /// gives nothing (the window is not on screen). The acceptance check reads frames with it.
    @MainActor
    static func image(of window: NSWindow) -> CGImage? {
      // CGWindowListCreateImage is unavailable in the macOS 26 SDK but still exported; ScreenCaptureKit would need
      // the permission this exists to avoid.
      guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
      let create = unsafeBitCast(symbol, to: CreateImage.self)
      // .optionIncludingWindow, .boundsIgnoreFraming | .bestResolution: one window alone, even when another app's
      // windows cover it; nothing but this app's own windows is ever read.
      return create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    @MainActor
    private static func write(to url: URL) -> Bool {
      guard let window = shotWindow else { return false }
      let shoot = { (shown: NSWindow) in image(of: shown) }
      guard var image = shoot(window) else { return false }
      // A sheet and a glass menu (GlassMenu, a child window) are windows of their own: each drawn over the window
      // where it sits, in the window's pixels.
      let above = ([window.attachedSheet].compactMap { $0 } + (window.childWindows ?? [])).filter(\.isVisible)
      for sheet in above {
        guard let sheetImage = shoot(sheet) else { continue }
        let scale = CGFloat(image.width) / window.frame.width
        let origin = CGPoint(
          x: (sheet.frame.minX - window.frame.minX) * scale, y: (sheet.frame.minY - window.frame.minY) * scale)
        guard
          let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(
          sheetImage,
          in: CGRect(origin: origin, size: CGSize(width: sheetImage.width, height: sheetImage.height)))
        guard let composed = context.makeImage() else { return false }
        image = composed
      }
      let rep = NSBitmapImageRep(cgImage: image)
      guard let data = rep.representation(using: .png, properties: [:]) else { return false }
      return (try? data.write(to: url)) != nil
    }
  }
#endif
