// The disk half of src/main/pty/preflight.ts: `assertCwdExists` with Node's `homedir()` and a directory check that
// follows links (`existsSync` and `statSync(...).isDirectory()`). The rule itself is WaviKit's
// `PtyValidate.assertCwdExists`.
import Foundation
import WaviKit

public enum PtyPreflight {
  /// `existsSync(path) && statSync(path).isDirectory()`, false on any error.
  public static func isDirectory(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
  }

  /// `os.homedir()`: `HOME` when set, else the account's home folder.
  public static func home(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
  }

  /// Throws `TR_CWD_MISSING:<cwd>` for a working directory that is not an existing directory.
  public static func assertCwdExists(
    _ cwd: String, home: String = home(), exists: (String) -> Bool = isDirectory
  ) throws(PtyPayloadError) {
    try PtyValidate.assertCwdExists(cwd, home: home, exists: exists)
  }
}
