// Debug builds only: `-WaviSnapshot <path.png>` writes the main window, as the window server composites it, to a PNG
// and quits. Screenshots for the Figma comparison without Screen Recording permission or clicks: an app may always
// capture its own windows.
#if DEBUG
  import AppKit

  enum WindowSnapshot {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// Schedules the snapshot when the launch arguments ask for one.
    @MainActor
    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviSnapshot") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let code: Int32 = write(to: URL(fileURLWithPath: path)) ? 0 : 1
        exit(code)
      }
    }

    @MainActor
    private static func write(to url: URL) -> Bool {
      // CGWindowListCreateImage is unavailable in the macOS 26 SDK but still exported; ScreenCaptureKit would need
      // the permission this exists to avoid.
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
      else { return false }
      let create = unsafeBitCast(symbol, to: CreateImage.self)
      // .optionIncludingWindow, .boundsIgnoreFraming | .bestResolution
      guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue()
      else { return false }
      let rep = NSBitmapImageRep(cgImage: image)
      guard let data = rep.representation(using: .png, properties: [:]) else { return false }
      return (try? data.write(to: url)) != nil
    }
  }
#endif
