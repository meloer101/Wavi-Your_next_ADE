// Debug builds only: synthetic mouse input for the window checks. Each event is a mouse event at a point in its
// window's coordinates, with no modifiers, and goes one of three ways: through the app's event queue (`post`, as the
// mouse delivers it, so a control that tracks the mouse reads the following events from the queue), straight to the
// window (`send`), or to a view's own handler with no hit testing (`deliver`). `click` is the mouse's whole click.
#if DEBUG
  import AppKit

  @MainActor
  enum CheckMouse {
    /// Through the app's event queue, behind what is already in it. Pressure defaults to 0 for a left release and 1
    /// for everything else.
    static func post(
      _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clicks: Int = 1, pressure: Float? = nil
    ) {
      if let event = event(type, at: point, in: window, clicks: clicks, pressure: pressure) {
        NSApp.postEvent(event, atStart: false)
      }
    }

    /// Straight to the window's `sendEvent`.
    static func send(
      _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clicks: Int = 1, pressure: Float? = nil
    ) {
      if let event = event(type, at: point, in: window, clicks: clicks, pressure: pressure) {
        window.sendEvent(event)
      }
    }

    /// A left press, drag or release at `point` (its window's coordinates) to `view`'s own handler.
    static func deliver(_ type: NSEvent.EventType, at point: NSPoint, to view: NSView) {
      guard let window = view.window, let event = event(type, at: point, in: window, clicks: 1, pressure: nil)
      else { return }
      switch type {
      case .leftMouseDown: view.mouseDown(with: event)
      case .leftMouseDragged: view.mouseDragged(with: event)
      default: view.mouseUp(with: event)
      }
    }

    /// A left click as the mouse delivers it, through the event queue: moved to `point` (window coordinates), 80 ms,
    /// pressed and released, then `settle` for what the click does.
    static func click(at point: NSPoint, in window: NSWindow, settle: Duration) async {
      post(.mouseMoved, at: point, in: window, clicks: 0)
      try? await Task.sleep(for: .milliseconds(80))
      post(.leftMouseDown, at: point, in: window)
      post(.leftMouseUp, at: point, in: window)
      try? await Task.sleep(for: settle)
    }

    private static func event(
      _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clicks: Int, pressure: Float?
    ) -> NSEvent? {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
        pressure: pressure ?? (type == .leftMouseUp ? 0 : 1))
    }
  }
#endif
