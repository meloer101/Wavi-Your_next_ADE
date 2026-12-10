// The linked app (`npm run app:install`, scripts/install-app.mjs) is a packaged shell whose entry runs a source
// checkout's build and names the checkout in TR_SOURCE_ROOT: the port of src/main/source-checkout.ts. Packaged, yet
// the files are the checkout's: resources come from it, its `out/` changes on every build, and there is no release to
// poll. Whether the app is packaged (`app.isPackaged`) is the app's to say; the result is kept for the run.
import Foundation
import Synchronization
import WaviKit

public final class SourceCheckout: Sendable {
  private let isPackaged: Bool
  private let environment: [String: String]
  private let exists: @Sendable (String) -> Bool
  private let cached = Mutex<String??>(nil)

  public init(
    isPackaged: Bool, environment: [String: String] = ProcessInfo.processInfo.environment,
    exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) {
    self.isPackaged = isPackaged
    self.environment = environment
    self.exists = exists
  }

  /// `sourceRoot`: the checkout the linked app runs, or nil (a dev run, the release build). Read once.
  public func sourceRoot() -> String? {
    cached.withLock { kept in
      if let kept { return kept }
      let root = environment["TR_SOURCE_ROOT"]
      let found: String? =
        if isPackaged, let root, !root.isEmpty, NodePath.isAbsolute(root), exists(NodePath.join(root, "out", "main")) {
          root
        } else {
          nil
        }
      kept = .some(found)
      return found
    }
  }

  /// `isDeveloperBuild`: a build of a working checkout (dev run or linked app): dev menu items, no update polling.
  public func isDeveloperBuild() -> Bool { !isPackaged || sourceRoot() != nil }
}
