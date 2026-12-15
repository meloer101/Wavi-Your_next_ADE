// What opens over or beside the main window: the ⌘K palette (Figma 138E), the new-session sheet (138F) and the
// settings window (138N; `settings` is a request the window clears once open), and a clicked notification's session
// (`notice`, cleared the same way). One object in the environment, so the sidebar, the toolbar, the menus and the
// palette open them the same way. A sheet over a window sits in its middle (CentredSheets); a popover never animates
// (StillPopovers).
import AppKit
import SwiftUI

@MainActor
@Observable
final class Overlays {
  var palette = false
  var newSession = false {
    didSet { noteSheet() }
  }
  /// The worktree folder the new-session sheet preselects as its workdir when it opens (the right panel's
  /// + 新建会话); the sheet clears it.
  var newSessionWorktree: String?
  /// The project the new-session sheet opens on (a project header's + and 新建会话…): chosen, with the 工作目录 it
  /// remembers; the sheet clears it.
  var newSessionProject: String?
  /// 看板 · GitHub's 交给 agent: the item's task the sheet opens with; the sheet clears it.
  var newSessionHand: HandTask?
  /// The project menu's 新建 leader…: the sheet opens with 作为 leader on; the sheet clears it.
  var newSessionLeader = false
  var settings = false
  /// ⇧⌘T's 定时任务 sheet over the main window.
  var schedules = false {
    didSet { noteSheet() }
  }
  /// The window a sheet opened in (AppWindows' key; nil: the main window): it stays there when another window takes
  /// the keyboard, and only that window's sheet clears the new-session sheet's preselection.
  private(set) var sheetWindow: String?
  /// The window with the keyboard, asked as a sheet opens (AppWindows.keyWindow; set by the app).
  @ObservationIgnored var keyWindow: () -> String? = { nil }
  /// A clicked system notification's tag (a session id, or StatusRules.overviewTag): the main window shows it, comes
  /// to the front and clears this.
  var notice: String?

  /// A sheet over the main window: the menus' window commands are off, as the Electron app's SHORTCUTS are.
  var sheetOpen: Bool { newSession || schedules }

  /// A sheet opening takes the window with the keyboard; the last one closing lets it go.
  private func noteSheet() {
    if !sheetOpen {
      sheetWindow = nil
    } else if sheetWindow == nil {
      sheetWindow = keyWindow()
    }
  }

  init(launch: LaunchPreview = LaunchPreview()) {
    palette = launch.overlay == .palette
    newSession = launch.overlay == .newSession
    settings = launch.overlay == .settings
  }
}

/// The overlays' launch names (`-WaviOverlay palette`), Debug builds only.
enum OverlayName: String {
  case palette
  case newSession
  case settings
}

/// PRD v1.329 (Figma 138F2): a sheet over a Wavi window — 新建会话, 合并, 归档, 定时任务, the git button's asks — sits in
/// the middle of the window, not hung from its toolbar (the Electron sheets share one centred scrim). AppKit places a
/// sheet where its parent's delegate says (`window(_:willPositionSheet:using:)`); SwiftUI's window delegate says
/// nothing there. So that one method is given to the delegate's class, once per class: added when the class has none,
/// wrapped (the old one still runs for other windows) when it has one. The object's class is never changed (a KVO
/// subclass of it, made before or after, finds the method through its superclass), and only windows that asked for it
/// (`register`) are centred; every other window's sheet goes where it went before.
struct CentredSheets: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { Probe() }
  func updateNSView(_ view: NSView, context: Context) { CentredSheets.register(view.window) }

  private final class Probe: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      CentredSheets.register(window)
    }
  }

  private typealias Place = @convention(c) (AnyObject, Selector, NSWindow, NSWindow, NSRect) -> NSRect

  private static let selector = #selector(NSWindowDelegate.window(_:willPositionSheet:using:))
  /// The windows whose sheets are centred, held weakly.
  private static let windows = NSHashTable<NSWindow>.weakObjects()
  /// The delegate classes given the method.
  private static var patched: Set<ObjectIdentifier> = []

  /// Centres `window`'s sheets from now on.
  static func register(_ window: NSWindow?) {
    guard let window else { return }
    if !windows.contains(window) { windows.add(window) }
    guard let delegate = window.delegate, var base: AnyClass = object_getClass(delegate) else { return }
    // A KVO subclass (`NSKVONotifying_…`) is the observing machinery's: the method goes on the class it stands for.
    while NSStringFromClass(base).hasPrefix("NSKVONotifying_"), let parent = class_getSuperclass(base) { base = parent }
    patch(base)
  }

  private static func patch(_ base: AnyClass) {
    guard !patched.contains(ObjectIdentifier(base)),
      let types = protocol_getMethodDescription(NSWindowDelegate.self, selector, false, true).types
    else { return }
    patched.insert(ObjectIdentifier(base))
    // The implementation the class has now, its own or inherited; nil when none answers the selector.
    let old = class_getInstanceMethod(base, selector).map {
      unsafeBitCast(method_getImplementation($0), to: Place.self)
    }
    let selector = selector
    let place: @convention(block) (AnyObject, NSWindow, NSWindow, NSRect) -> NSRect = { delegate, window, sheet, rect in
      let centred = MainActor.assumeIsolated { windows.contains(window) }
      if centred { return MainActor.assumeIsolated { CentredSheets.rect(for: sheet, in: window) } }
      return old?(delegate, selector, window, sheet, rect) ?? rect
    }
    let implementation = imp_implementationWithBlock(place)
    // Added to this class (an inherited one stays its parent's); replaced only when the class defines its own.
    if !class_addMethod(base, selector, implementation, types), let own = class_getInstanceMethod(base, selector) {
      method_setImplementation(own, implementation)
    }
  }

  /// Where the sheet's top edge goes: half the sheet above the middle of the window (its content runs under the
  /// toolbar), across its width.
  static func rect(for sheet: NSWindow, in window: NSWindow) -> NSRect {
    let content = window.contentView?.frame ?? window.contentLayoutRect
    let top = min(content.maxY, content.midY + sheet.frame.height / 2)
    return NSRect(x: content.minX, y: top, width: content.width, height: 0)
  }
}

/// Workaround for a macOS 26.3 crash, agreed by the author 2026-12-15: drop it once macOS stops crashing without it.
/// R0 (2026-12-15): no popover in the app animates. SwiftUI's `.popover` keeps its NSPopover the size of its content:
/// when the content grows or shrinks while the popover is on screen (the usage popover when fresh figures come in, the
/// todo list while the agent works), `NSHostingView.windowDidLayout` sets the popover's content size from inside the
/// window's layout pass, and an NSPopover that `animates` makes that resize `setFrame(_:display:animate: true)`, which
/// spins a nested run loop until the animation ends. On macOS 26.3 that layout pass runs inside the UpdateCycle
/// driver's frame; the nested run loop's entry observer re-enters the driver, which calls a step that is not set:
/// SIGSEGV at 0 on the main thread with no Wavi frame (UpdateCycle traps such a nested run loop elsewhere as
/// `ERROR_NESTED_RUN_LOOP_IS_NOT_SUPPORTED_DURING_THIS_OPERATION`). An NSPopover that does not animate sets the frame at
/// once. `animates` is turned off as each popover is about to show, before AppKit picks how to order it in, so it
/// opens, resizes and closes without animating; there is no public switch for the resize alone.
@MainActor
enum StillPopovers {
  /// Once, at launch: every NSPopover shown from then on, SwiftUI's included.
  static func start() {
    // No queue: the block runs inside `show`, before the popover window is ordered in.
    NotificationCenter.default.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: nil) { note in
      let popover = note.object as? NSPopover
      MainActor.assumeIsolated { popover?.animates = false }
    }
  }
}
