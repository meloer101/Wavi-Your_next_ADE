// The grammars behind WaviKit's Highlight (src/renderer/gui/highlight.ts): the Electron app's lowlight with
// highlight.js's common languages, bundled unmodified in Resources/lowlight.js (generated and kept current by
// src/renderer/gui/highlight.vectors.test.ts) and run in JavaScriptCore, so the native app colours code exactly as the
// Electron app does. One JSContext, made on the first call, used only on its own serial queue (never the main thread)
// and released after `idleInterval` without a request (the next one makes it again); code over the limit or in an
// unknown language never reaches it. Callers get value snapshots (token lines).
import Foundation
import JavaScriptCore
import WaviKit

public final class CodeHighlighter: @unchecked Sendable {
  /// The app's one highlighter (and its one JSContext).
  public static let shared = CodeHighlighter()

  // Each work item drains its autorelease pool, so the JSValues and strings a call returns go with it.
  private let queue = DispatchQueue(
    label: "app.wavi.code-highlighter", qos: .userInitiated, autoreleaseFrequency: .workItem)
  // Touched only on `queue`.
  private var api: JSValue?
  /// The context `api` lives in, held weakly: nil once it is really gone.
  private weak var context: JSContext?
  private var loadFailed = false
  private var registeredCache: [String: Bool] = [:]
  private var idle: TimeInterval
  /// Bumped by every request; the idle release only runs when none came after the one that scheduled it.
  private var requests = 0

  /// `idleInterval`: how long the JSContext stays without a request before it is released (2 minutes in the app).
  public init(idleInterval: TimeInterval = 120) {
    idle = idleInterval
  }

  /// The idle interval, settable for a check that cannot wait 2 minutes; takes effect from the next request.
  public var idleInterval: TimeInterval {
    get { queue.sync { idle } }
    set { queue.sync { idle = newValue } }
  }

  /// Whether the JSContext exists now (not only whether it is still referenced here).
  public var isLoaded: Bool { queue.sync { context != nil } }

  /// The code as lines of tokens (highlight.ts `highlightLines`); nil leaves it plain: an unknown language, over `max`
  /// UTF-16 units, or a grammar that throws.
  public func lines(_ code: String, language: String, max: Int = Highlight.maxChars) async -> [[HighlightToken]]? {
    // The size check runs before the queue: a large file is never handed to JavaScript.
    if code.utf16.count > max { return nil }
    return await run {
      Highlight.lines(
        code, language: language, max: max, registered: self.registered, highlight: self.tree)
    }
  }

  /// The language of a file (highlight.ts `languageOfPath`), or nil.
  public func language(ofPath path: String) async -> String? {
    await run { Highlight.language(ofPath: path, registered: self.registered) }
  }

  private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async {
        let result = work()
        self.scheduleRelease()
        continuation.resume(returning: result)
      }
    }
  }

  // MARK: On the queue

  /// After `idle` with no other request, drop the context (its VM and heap go with the last reference).
  private func scheduleRelease() {
    requests += 1
    guard api != nil else { return }
    let request = requests
    queue.asyncAfter(deadline: .now() + idle) { [weak self] in
      guard let self, self.requests == request, let api = self.api else { return }
      JSGarbageCollect(api.context.jsGlobalContextRef)
      self.api = nil
    }
  }

  private func load() -> JSValue? {
    if let api { return api }
    if loadFailed { return nil }
    guard let url = Bundle.module.url(forResource: "lowlight", withExtension: "js"),
      let source = try? String(contentsOf: url, encoding: .utf8), let context = JSContext()
    else {
      loadFailed = true
      return nil
    }
    context.name = "Wavi code highlighter"
    context.evaluateScript(source, withSourceURL: url)
    let value = context.objectForKeyedSubscript("waviLowlight")
    guard context.exception == nil, let value, value.isObject else {
      loadFailed = true
      return nil
    }
    api = value
    self.context = context
    return value
  }

  private func registered(_ name: String) -> Bool {
    if let known = registeredCache[name] { return known }
    let known = load()?.invokeMethod("registered", withArguments: [name])?.toBool() ?? false
    registeredCache[name] = known
    return known
  }

  private func tree(_ language: String, _ code: String) -> HastNode? {
    guard let api = load(), let result = api.invokeMethod("highlight", withArguments: [language, code]),
      result.isString, let json = result.toString()
    else { return nil }
    api.context.exception = nil
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))).flatMap { HastNode(json: $0) }
  }
}
