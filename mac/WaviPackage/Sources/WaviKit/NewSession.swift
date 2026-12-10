// What 新建会话 names things by: the port of `slugify` in src/shared/new-session.ts, the one part of it that 看板 ·
// GitHub's branch names need so far (PRD §6.21). Vectors: Tests/WaviKitTests/Vectors/github-board.json (`slugify`).
import Foundation

public enum NewSession {
  /// Lowercase ASCII words joined by `-`; accents dropped, anything else removed: NFKD, the combining marks U+0300–036F
  /// out, lower case, every run of anything but `a-z0-9` one `-`, none at either end.
  public static func slugify(_ text: String) -> String {
    let lowered = text.decomposedStringWithCompatibilityMapping.utf16.filter { !(0x0300...0x036F).contains($0) }
    var out: [UInt16] = []
    var dash = false
    for unit in JSText.string(lowered).lowercased().utf16 {
      if JSCheck.isLowerOrDigit(unit) {
        if dash && !out.isEmpty { out.append(0x2D) }
        out.append(unit)
        dash = false
      } else {
        dash = true
      }
    }
    return JSText.string(out)
  }
}
