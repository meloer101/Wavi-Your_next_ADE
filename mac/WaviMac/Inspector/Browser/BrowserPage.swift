// One worktree's page in the built-in browser (PRD F17 · 浏览器; host.ts `create`): a WKWebView in the worktree's own
// data store (this machine and the LAN) or the shared one (every other site). A view's data store is fixed, so a main
// frame navigation into the other kind of address is cancelled here and loaded by BrowserPages in a new view
// (`rescope`). Only http(s) and, in the local store, the worktree's own `wavi-file:` pages load; a page never reaches a
// file of the worktree from a subframe unless it is a `wavi-file:` page of that worktree itself. Self-signed
// certificates are accepted for this machine's host names only (v1.298); every other host keeps WebKit's check.
// Pop-ups follow `decidePopup` (a sign-in window opens in the system browser: no in-app pop-up windows yet), downloads
// and permission requests are refused, with a notice for the first two.
import AppKit
import WaviKit
import WebKit

@MainActor
final class BrowserPage: NSObject {
  let worktree: String
  let scope: BrowserRules.PageScope
  let webView: WKWebView
  weak var owner: BrowserPages?
  var lastShown = 0.0
  private var observations: [NSKeyValueObservation] = []

  /// Safari's tokens: sign-in pages refuse a browser that says it is embedded in an app (`pageUserAgent`).
  static let applicationName = "Version/26.0 Safari/605.1.15"

  init(worktree: String, scope: BrowserRules.PageScope, store: WKWebsiteDataStore, owner: BrowserPages) {
    self.worktree = worktree
    self.scope = scope
    self.owner = owner
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    configuration.applicationNameForUserAgent = Self.applicationName
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    // Only this worktree's own local view serves its files; the web view has no handler for the scheme.
    if scope == .local {
      configuration.setURLSchemeHandler(WorktreeFileScheme(worktree: worktree), forURLScheme: BrowserRules.fileScheme)
    }
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.underPageBackgroundColor = .textBackgroundColor
    let changed: @Sendable (WKWebView) -> Void = { [weak self] _ in
      MainActor.assumeIsolated { self?.report() }
    }
    observations = [
      webView.observe(\.url) { view, _ in changed(view) },
      webView.observe(\.title) { view, _ in changed(view) },
      webView.observe(\.isLoading) { view, _ in changed(view) },
      webView.observe(\.canGoBack) { view, _ in changed(view) },
      webView.observe(\.canGoForward) { view, _ in changed(view) },
    ]
  }

  private func report(loadError: String?? = nil) {
    owner?.pageChanged(self, loadError: loadError)
  }

  func close() {
    observations = []
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.removeFromSuperview()
  }

  /// The text for a failed main-frame load (`loadErrorText`).
  static func loadErrorText(_ error: NSError, url: String) -> String {
    let host = WebURL.parse(url)?.hostAndPort ?? url
    switch error.code {
    case NSURLErrorCannotConnectToHost: return String(localized: "\(host) 没有响应：没有程序在监听这个端口")
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return String(localized: "找不到 \(host)")
    case NSURLErrorNotConnectedToInternet: return String(localized: "网络未连接")
    case NSURLErrorTimedOut: return String(localized: "\(host) 连接超时")
    default: return String(localized: "打不开 \(host)（\(error.localizedDescription)）")
    }
  }
}

extension BrowserPage: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
  ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    let url = action.request.url?.absoluteString ?? ""
    if action.shouldPerformDownload {
      owner?.downloadRefused(worktree, file: action.request.url?.lastPathComponent)
      return (.cancel, preferences)
    }
    guard action.targetFrame?.isMainFrame ?? true else {
      // A frame may load a worktree file only inside a `wavi-file:` page of that worktree.
      let allowed =
        !BrowserRules.isFileUrl(url)
        || BrowserRules.fileRequestAllowed(mainFrame: false, url: url, initiatorUrl: webView.url?.absoluteString)
      return (allowed ? .allow : .cancel, preferences)
    }
    // A page loaded from a string (the preview) is the one navigation that is not an http(s) address.
    if url == "about:blank" { return (.allow, preferences) }
    guard BrowserRules.isAllowedUrl(url) else { return (.cancel, preferences) }
    if BrowserRules.pageScope(url) != scope {
      // A web site never reaches this machine's files; any other crossing loads in the other data store's view.
      if !BrowserRules.isFileUrl(url) { owner?.cross(self, to: url) }
      return (.cancel, preferences)
    }
    return (.allow, preferences)
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
    -> WKNavigationResponsePolicy
  {
    guard response.isForMainFrame, !response.canShowMIMEType else { return .allow }
    owner?.downloadRefused(worktree, file: response.response.suggestedFilename)
    return .cancel
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    report(loadError: .some(nil))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    report(loadError: .some(nil))
    owner?.remember(self)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
  ) {
    failed(error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    failed(error)
  }

  private func failed(_ error: any Error) {
    let error = error as NSError
    // Cancelled (another navigation took over, or a policy said no): nothing failed.
    if error.code == NSURLErrorCancelled || (error.domain == WKErrorDomain && error.code == 102) { return }
    let url =
      (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? webView.url?.absoluteString
      ?? owner?.state(worktree).url ?? ""
    owner?.loadFailed(self, url: url, text: Self.loadErrorText(error, url: url))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    report(loadError: .some(String(localized: "页面崩溃了，点刷新重新载入")))
  }

  func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (
    URLSession.AuthChallengeDisposition, URLCredential?
  ) {
    BrowserTrust.decide(challenge)
  }
}

extension BrowserPage: WKUIDelegate {
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    let url = action.request.url?.absoluteString ?? ""
    // WebKit only asks here after the user pressed a key or the mouse (javaScriptCanOpenWindowsAutomatically is off).
    owner?.popup(self, url: url, sized: windowFeatures.width != nil || windowFeatures.height != nil)
    return nil
  }
}

/// Which TLS certificates the pages accept (PRD F17 v1.298): any for this machine's host names, like Chrome's
/// `allow-insecure-localhost`; every other host (LAN, `.local`, `.test`, the web) keeps the system's check.
enum BrowserTrust {
  static func acceptsAnyCertificate(host: String) -> Bool { BrowserRules.isLoopbackHost(host) }

  static func decide(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
      acceptsAnyCertificate(host: space.host)
    else { return (.performDefaultHandling, nil) }
    return (.useCredential, URLCredential(trust: trust))
  }
}
