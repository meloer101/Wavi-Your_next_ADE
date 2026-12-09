// One-line description of what an agent is doing, from a PreToolUse payload (PRD §3.2). Port of
// src/shared/current-action.ts; Tests/WaviKitTests/Vectors/current-action.json holds its outputs in both languages.
import Foundation

public enum CurrentAction {
  static let bashPreviewUnits = 40
  static let detailPreviewUnits = 60

  /// Last path segment; tolerates trailing slashes and Windows separators.
  public static func basename(_ path: String) -> String {
    let parts = path.unicodeScalars.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    guard let last = parts.last else { return path }
    return String(String.UnicodeScalarView(last))
  }

  /// The action line for a tool call; unknown tools (and known ones without usable input) fall back to the tool name.
  public static func line(tool: String, input: [String: JSONValue], lang: Lang) -> String {
    func str(_ key: String) -> String? {
      guard let value = input[key]?.string, !JSText.trim(ArraySlice(value.utf16)).isEmpty else {
        return nil
      }
      return value
    }
    switch tool {
    case "Read":
      guard let path = str("file_path") else { return tool }
      return localized("读取 \(basename(path))", lang)
    case "Edit", "Write", "MultiEdit", "NotebookEdit":
      guard let path = str("file_path") ?? str("notebook_path") else { return tool }
      return localized("编辑 \(basename(path))", lang)
    case "Bash":
      guard let command = str("command") else { return tool }
      return localized("运行 \(oneLine(command, bashPreviewUnits))", lang)
    case "Grep", "Glob":
      guard let pattern = str("pattern") else { return tool }
      return localized("搜索 '\(oneLine(pattern, detailPreviewUnits))'", lang)
    case "WebSearch":
      guard let query = str("query") else { return tool }
      return localized("搜索 '\(oneLine(query, detailPreviewUnits))'", lang)
    case "WebFetch":
      guard let url = str("url") else { return tool }
      return localized("抓取 \(host(url) ?? url)", lang)
    case "Task", "Agent":
      guard let description = str("description") ?? str("prompt") else { return tool }
      return localized("子任务：\(oneLine(description, detailPreviewUnits))", lang)
    case "AskUserQuestion":
      // Only a non-empty string counts (JavaScript truthiness); a blank one still makes a line.
      guard case .array(let questions) = input["questions"],
        let question = questions.first?["question"]?.string, !question.isEmpty
      else { return localized("提问", lang) }
      return localized("提问：\(oneLine(question, detailPreviewUnits))", lang)
    case "ExitPlanMode":
      return localized("确认计划", lang)
    default:
      return tool
    }
  }

  /// An http(s) URL's host, lowercased, with the port when it is not the scheme's default; nil for anything else, which
  /// the line shows as written (the TS's `new URL(url).host || url`). Covers the URLs agents fetch, not every edge of
  /// the WHATWG parser (PRD §6.21 行为标准).
  static func host(_ url: String) -> String? {
    guard let components = URLComponents(string: url), let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https", let host = components.host?.lowercased(), !host.isEmpty
    else { return nil }
    guard let port = components.port, port != (scheme == "https" ? 443 : 80) else { return host }
    return "\(host):\(port)"
  }

  /// Whitespace collapsed, at most `max` UTF-16 units, then an ellipsis.
  static func oneLine(_ text: String, _ max: Int) -> String {
    let flat = JSText.collapseWhitespace(text.utf16)
    return flat.count > max ? JSText.string(flat.prefix(max)) + "…" : JSText.string(flat)
  }
}
