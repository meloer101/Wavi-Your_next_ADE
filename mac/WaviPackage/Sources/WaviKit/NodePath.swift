// Node's `path.posix` as the main process's git and file modules use it (`normalize`, `join`, `resolve`, `relative`,
// `dirname`, `extname`, `isAbsolute`; PRD §6.21): the same strings out, read in UTF-16 units like JavaScript's. Port of Node's
// lib/path.js (MIT); Tests/WaviKitTests/Vectors/worktree-files-main.json replays Node's own outputs.
import Foundation

public enum NodePath {
  static let slash: UInt16 = 0x2F
  static let dot: UInt16 = 0x2E

  /// `path.isAbsolute(p)`: starts with `/`.
  public static func isAbsolute(_ path: String) -> Bool { path.utf16.first == slash }

  /// Node's `normalizeString`: `.` and `..` segments folded, repeated slashes dropped; `allowAboveRoot` keeps the `..`
  /// a relative path climbs with.
  static func normalizeString(_ path: [UInt16], allowAboveRoot: Bool) -> [UInt16] {
    var res: [UInt16] = []
    var lastSegmentLength = 0
    var lastSlash = -1
    var dots = 0
    var code: UInt16 = 0
    var i = 0
    while i <= path.count {
      defer { i += 1 }
      if i < path.count {
        code = path[i]
      } else if code == slash {
        break
      } else {
        code = slash
      }
      if code == slash {
        if lastSlash == i - 1 || dots == 1 {
          // NOOP
        } else if dots == 2 {
          if res.count < 2 || lastSegmentLength != 2 || res[res.count - 1] != dot || res[res.count - 2] != dot {
            if res.count > 2 {
              if let index = res.lastIndex(of: slash) {
                res = Array(res[..<index])
                lastSegmentLength = res.count - 1 - (res.lastIndex(of: slash) ?? -1)
              } else {
                res = []
                lastSegmentLength = 0
              }
              lastSlash = i
              dots = 0
              continue
            } else if !res.isEmpty {
              res = []
              lastSegmentLength = 0
              lastSlash = i
              dots = 0
              continue
            }
          }
          if allowAboveRoot {
            res += res.isEmpty ? [dot, dot] : [slash, dot, dot]
            lastSegmentLength = 2
          }
        } else {
          if !res.isEmpty { res.append(slash) }
          res += path[(lastSlash + 1)..<i]
          lastSegmentLength = i - lastSlash - 1
        }
        lastSlash = i
        dots = 0
      } else if code == dot && dots != -1 {
        dots += 1
      } else {
        dots = -1
      }
    }
    return res
  }

  /// `path.posix.normalize(p)`.
  public static func normalize(_ path: String) -> String {
    let units = Array(path.utf16)
    if units.isEmpty { return "." }
    let absolute = units[0] == slash
    let trailing = units[units.count - 1] == slash
    var out = normalizeString(units, allowAboveRoot: !absolute)
    if out.isEmpty {
      if absolute { return "/" }
      return trailing ? "./" : "."
    }
    if trailing { out.append(slash) }
    return JSText.string(absolute ? [slash] + out : out)
  }

  /// `path.posix.join(...parts)`.
  public static func join(_ parts: String...) -> String { join(parts) }
  public static func join(_ parts: [String]) -> String {
    let kept = parts.filter { !$0.isEmpty }
    if kept.isEmpty { return "." }
    return normalize(kept.joined(separator: "/"))
  }

  /// `path.posix.resolve(...parts)`; a relative result is resolved against `cwd` (the process's working directory).
  public static func resolve(_ parts: [String], cwd: String = FileManager.default.currentDirectoryPath) -> String {
    var resolved: [UInt16] = []
    var absolute = false
    // Right to left until a part is absolute; the working directory comes last.
    var index = parts.count - 1
    while index >= -1 && !absolute {
      let part = index >= 0 ? parts[index] : cwd
      index -= 1
      if part.isEmpty { continue }
      resolved = Array(part.utf16) + [slash] + resolved
      absolute = part.utf16.first == slash
    }
    let out = normalizeString(resolved, allowAboveRoot: !absolute)
    if absolute { return JSText.string([slash] + out) }
    return out.isEmpty ? "." : JSText.string(out)
  }

  /// `path.posix.relative(from, to)`.
  public static func relative(
    _ fromPath: String, _ toPath: String, cwd: String = FileManager.default.currentDirectoryPath
  ) -> String {
    if fromPath.jsEquals(toPath) { return "" }
    let from = Array(resolve([fromPath], cwd: cwd).utf16)
    let to = Array(resolve([toPath], cwd: cwd).utf16)
    if from == to { return "" }
    let fromStart = 1
    let fromEnd = from.count
    let fromLen = fromEnd - fromStart
    let toStart = 1
    let toLen = to.count - toStart
    let length = Swift.min(fromLen, toLen)
    var lastCommonSep = -1
    var i = 0
    while i < length {
      let code = from[fromStart + i]
      if code != to[toStart + i] { break }
      if code == slash { lastCommonSep = i }
      i += 1
    }
    if i == length {
      if toLen > length {
        if to[toStart + i] == slash { return JSText.string(to[(toStart + i + 1)...]) }
        if i == 0 { return JSText.string(to[(toStart + i)...]) }
      } else if fromLen > length {
        if from[fromStart + i] == slash {
          lastCommonSep = i
        } else if i == 0 {
          lastCommonSep = 0
        }
      }
    }
    var out: [UInt16] = []
    var j = fromStart + lastCommonSep + 1
    while j <= fromEnd {
      if j == fromEnd || from[j] == slash { out += out.isEmpty ? [dot, dot] : [slash, dot, dot] }
      j += 1
    }
    return JSText.string(out + to[(toStart + lastCommonSep)...])
  }

  /// `path.posix.dirname(p)`.
  public static func dirname(_ path: String) -> String {
    let units = Array(path.utf16)
    if units.isEmpty { return "." }
    let hasRoot = units[0] == slash
    var end = -1
    var matchedSlash = true
    var i = units.count - 1
    while i >= 1 {
      if units[i] == slash {
        if !matchedSlash {
          end = i
          break
        }
      } else {
        matchedSlash = false
      }
      i -= 1
    }
    if end == -1 { return hasRoot ? "/" : "." }
    if hasRoot && end == 1 { return "//" }
    return JSText.string(units[..<end])
  }

  /// `path.posix.basename(p, ext)`: the last part, trailing slashes ignored; `ext` is cut off its end unless it is the
  /// whole part.
  public static func basename(_ path: String, ext: String? = nil) -> String {
    let base = path.jsSplit("/").last { !$0.isEmpty } ?? ""
    guard let ext, !ext.isEmpty, !base.jsEquals(ext), base.jsEnds(with: ext) else { return base }
    return JSText.string(base.utf16.dropLast(ext.utf16.count))
  }

  /// `path.posix.extname(p)`: from the last `.` of the last segment to its end; '' when that segment has no dot, starts
  /// with its only dot, or is `..`.
  public static func extname(_ path: String) -> String {
    let units = Array(path.utf16)
    var startDot = -1
    var startPart = 0
    var end = -1
    var matchedSlash = true
    // 0: no dot seen yet; 1: a dot before the last one; -1: a non-dot before the last dot.
    var preDotState = 0
    var i = units.count - 1
    while i >= 0 {
      let code = units[i]
      if code == slash {
        if !matchedSlash {
          startPart = i + 1
          break
        }
        i -= 1
        continue
      }
      if end == -1 {
        matchedSlash = false
        end = i + 1
      }
      if code == dot {
        if startDot == -1 {
          startDot = i
        } else if preDotState != 1 {
          preDotState = 1
        }
      } else if startDot != -1 {
        preDotState = -1
      }
      i -= 1
    }
    if startDot == -1 || end == -1 || preDotState == 0
      || (preDotState == 1 && startDot == end - 1 && startDot == startPart + 1)
    {
      return ""
    }
    return JSText.string(units[startDot..<end])
  }
}
