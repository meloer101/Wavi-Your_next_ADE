// A PTY's working directory, ported from src/pty-host/env.ts (the environment and the shell are WaviKit's PtyEnv.swift).
import Foundation

/// Expands a leading `~`, and falls back to the home directory if the result is not an existing directory.
func resolveCwd(_ cwd: String, home: String, isDirectory: (String) -> Bool = defaultIsDirectory) -> String {
  var candidate = cwd
  if candidate == "~" {
    candidate = home
  } else if candidate.hasPrefix("~/") {
    candidate = (home as NSString).appendingPathComponent(String(candidate.dropFirst(2)))
  }
  return candidate.hasPrefix("/") && isDirectory(candidate) ? candidate : home
}

private func defaultIsDirectory(_ path: String) -> Bool {
  var isDirectory: ObjCBool = false
  return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
}

/// Node's `os.homedir()`: $HOME, else the user database.
func homeDirectory() -> String {
  if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty { return home }
  return NSHomeDirectory()
}
