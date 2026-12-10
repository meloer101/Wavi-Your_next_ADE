// Pure rules of the app's hook plumbing (src/main/hooks): whether a phone may hold a permission behind the daemon
// (daemon-endpoint.ts `relayOutlastsHold`), the comment lines an administrator's Gemini / Qwen defaults file may carry
// (cli-adapters.ts `readAdminDefaults`), a package.json's scripts (package-scripts.ts `parseScripts`), and which leftover
// hook folders of the Electron app are sweep candidates (hook-dir.ts `candidates`). WaviCore does the file work.
import Foundation

extension HookEndpointInfo {
  /// Whether a PermissionRequest may be held for a phone (PRD F22): always on the app's own hook server (`nil`), and
  /// behind the daemon only when it waits on the relay longer than the hold lasts. An older daemon answers Claude empty
  /// after 10 s while the hold would still look answerable, and an answer from the phone would never reach the agent.
  public static func relayOutlastsHold(_ target: HookEndpointInfo?, holdMs: Int) -> Bool {
    guard let target else { return true }
    return (target.permissionRelayMs ?? 0) > holdMs
  }
}

public enum CliAdapterRules {
  private static let commentLine = JSRegex(#"^\s*//.*$"#, multiline: true)

  /// `text.replace(/^\s*\/\/.*$/gm, '')`: whole-line `//` comments, with JavaScript's whitespace and line terminators
  /// (a BOM before the comment goes too, and U+2028 starts a line).
  public static func stripLineComments(_ text: String) -> String {
    commentLine.regex.stringByReplacingMatches(
      in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: "")
  }
}

public enum PackageScripts {
  /// A package.json larger than this is not read.
  public static let maxBytes = 1_000_000
  /// How many package.json files the reader keeps.
  public static let maxCached = 64

  /// The string entries of `scripts` (`parseScripts` after the read); nil when the text is not JSON or `scripts` is not
  /// an object. As `Object.entries` does, an array of scripts is keyed by index and a repeated key keeps its last value.
  public static func parse(_ text: String) -> [String: String]? {
    guard let parsed = OrderedJSON.parse(text) else { return nil }
    switch parsed["scripts"] {
    case .object(let scripts):
      var out: [String: String] = [:]
      for entry in scripts.entries { if let value = entry.value.string { out[entry.key] = value } }
      return out
    case .array(let items):
      var out: [String: String] = [:]
      for (index, item) in items.enumerated() { if let value = item.string { out[String(index)] = value } }
      return out
    default: return nil
    }
  }
}

/// The hook folders earlier runs of the Electron app's own hook server left (hook-dir.ts): `<userData>/hooks/<pid>`, the
/// legacy `$TMPDIR/tr-hooks-*` and the short `/tmp/tr-<uid>-<8 hex>` fallback. The daemon's stable folders
/// (`<profile>/daemon/hooks`, `/tmp/tr-<uid>-ptyh-<hash>`) never match.
public enum StaleHookDirs {
  public enum Root: Sendable {
    /// `<userData>/hooks`.
    case profile
    /// `os.tmpdir()`.
    case legacy
    /// `/tmp`.
    case fallback
  }

  /// The socket each of those folders held (server.ts `SOCKET_NAME`).
  public static let socketName = "hook.sock"
  /// Folders younger than this are never swept: another instance may be between mkdir and listen.
  public static let minSweepAgeMs = 10_000.0

  private static let pid = JSRegex(#"^\d+$"#)
  private static let legacy = JSRegex(#"^tr-hooks-[A-Za-z0-9]+$"#)

  /// Whether `name` in that root is one of ours.
  public static func accepts(_ root: Root, name: String, uid: UInt32) -> Bool {
    switch root {
    case .profile: pid.test(name)
    case .legacy: legacy.test(name)
    case .fallback: JSRegex("^tr-\(uid)-[0-9a-f]{8}$").test(name)
    }
  }
}
