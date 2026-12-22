// A sign-in pop-up of a built-in browser page (PRD F17, Figma 145D; host.ts `popupOptions` / `adoptPopup`): the
// WKWebView WebKit asked for in `createWebViewWith`, in a small titled window over the app (a child of the page's
// window when that is on a screen, else of the app's main window, else centred; never of the off-screen window a page
// is parked in for an agent's command), so the page that opened it keeps it as `window.opener` and gets the sign-in result. The pop-up runs in the
// page's data store with the page's rules: only http(s) loads, never a `wavi-file:` page; a pop-up the pop-up opens
// loads in this same window; `window.close()` closes it. Closing the page closes its pop-ups.
import AppKit
import WaviKit
import WebKit

@MainActor
final class BrowserPopup: NSObject {
  let webView: WKWebView
  let window: NSWindow
  private weak var page: BrowserPage?
  private var observation: NSKeyValueObservation?

  /// Electron's default pop-up size when the page asks for none.
  static let defaultSize = NSSize(width: 460, height: 560)

  init(page: BrowserPage, configuration: WKWebViewConfiguration, features: WKWindowFeatures) {
    self.page = page
    webView = WKWebView(frame: .zero, configuration: configuration)
    let size = NSSize(
      width: features.width.map { CGFloat(truncating: $0) } ?? Self.defaultSize.width,
      height: features.height.map { CGFloat(truncating: $0) } ?? Self.defaultSize.height)
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: max(240, size.width), height: max(200, size.height))),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    window.contentView = webView
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.fullScreenNone]
    window.backgroundColor = .white
    window.delegate = self
    observation = webView.observe(\.url) { [weak self] view, _ in
      let host = view.url.flatMap { WebURL.parse($0.absoluteString)?.hostAndPort } ?? ""
      MainActor.assumeIsolated { self?.window.title = host }
    }
    // A window off every screen (BrowserPages.park) is no parent: the pop-up would open off screen with it.
    let parent = [page.webView.window, NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first {
      $0.isVisible && $0.screen != nil
    }
    if let parent {
      let frame = parent.frame
      window.setFrameOrigin(
        NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
      parent.addChildWindow(window, ordered: .above)
    } else {
      window.center()
    }
    window.makeKeyAndOrderFront(nil)
  }

  func close() {
    observation = nil
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    window.parent?.removeChildWindow(window)
    window.delegate = nil
    window.close()
    page?.popupClosed(self)
  }

  private static func allowed(_ url: String) -> Bool {
    url.isEmpty || url == "about:blank" || (BrowserRules.isAllowedUrl(url) && !BrowserRules.isFileUrl(url))
  }
}

extension BrowserPopup: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
  ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    if action.shouldPerformDownload { return (.cancel, preferences) }
    return (Self.allowed(action.request.url?.absoluteString ?? "") ? .allow : .cancel, preferences)
  }

  func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (
    URLSession.AuthChallengeDisposition, URLCredential?
  ) {
    BrowserTrust.decide(challenge)
  }
}

extension BrowserPopup: WKUIDelegate {
  /// A pop-up opening another (some sign-in flows do): loaded in this window, never a third one.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = action.request.url, Self.allowed(url.absoluteString) { webView.load(URLRequest(url: url)) }
    return nil
  }

  /// Camera and microphone: refused, as in the page (BrowserPage).
  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision {
    .deny
  }

  func webViewDidClose(_ webView: WKWebView) { close() }
}

extension BrowserPopup: NSWindowDelegate {
  func windowWillClose(_ notification: Notification) {
    observation = nil
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    page?.popupClosed(self)
  }
}
