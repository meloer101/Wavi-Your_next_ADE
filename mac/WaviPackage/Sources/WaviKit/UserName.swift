// The account's full name for the welcome greeting (PRD F18): the pure half of src/main/user-name.ts. macOS keeps it
// in the directory service and `id -F` prints it (WaviCore's `UserFullName` runs it). Replayed against
// Vectors/user-name.json (src/main/user-name.vectors.test.ts).

public enum UserName {
  static let maxLength = 64

  /// `cleanFullName`: the first line of `id -F`, trimmed; '' for empty or implausibly long output (over 64 UTF-16
  /// units). The short login name reads worse than no name at all, so nothing stands in for it.
  public static func cleanFullName(_ output: String) -> String {
    let name = (output.jsSplit("\n").first ?? "").jsTrimmed
    return name.jsLength <= maxLength ? name : ""
  }
}
