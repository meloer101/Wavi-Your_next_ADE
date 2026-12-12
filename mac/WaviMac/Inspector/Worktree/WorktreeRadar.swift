// The conflict radar on the Worktree view's rows (PRD F4, Figma 85B″ in the Electron app): the row's last column says
// 冲突 or 落后 with a shape that says it too (an octagon for a conflict, an arrow for a base that moved on), the full
// mark in its tooltip and accessible name; the selected row lists one line per conflicting worktree, one for the
// base, one for a moved base. The port of src/renderer/conflict-radar/RadarTag.tsx (`short`) and model.ts
// `radarDetailLines`; the marks come from WaviKit ConflictRadarRules through WorktreeServices.
import SwiftUI
import WaviKit

/// One detail line of a mark: the text, then the files in the mono face; the hover has each file with its reason.
struct RadarDetailLine: Equatable {
  let text: String
  let files: String
  let help: String

  /// The selected row's lines for `mark` (`radarDetailLines`).
  static func lines(_ mark: RadarMark) -> [RadarDetailLine] {
    let separator = String(ui: "、")
    func files(_ conflicts: [MergeConflict]) -> String { conflicts.map(\.path).joined(separator: separator) }
    func reasons(_ conflicts: [MergeConflict]) -> String {
      conflicts.map { conflict in
        let reason = GitHandoff.conflictReason(conflict.type, lang: WorktreeGit.lang)
        return String(ui: "\(conflict.path)（\(reason)）")
      }.joined(separator: "\n")
    }
    var lines = mark.pairs.map { pair in
      RadarDetailLine(
        text: String(ui: "和 \(pair.name) 冲突"), files: files(pair.conflicts),
        help: String(ui: "和 \(pair.name) 会冲突：\n\(reasons(pair.conflicts))"))
    }
    let me = mark.selfWorktree
    if !me.baseConflicts.isEmpty {
      lines.append(
        RadarDetailLine(
          text: String(ui: "和 \(me.base) 冲突"), files: files(me.baseConflicts),
          help: String(ui: "合并到 \(me.base) 会冲突：\n\(reasons(me.baseConflicts))")))
    }
    if me.behind > 0 && (me.baseMoved || !me.baseConflicts.isEmpty) {
      let text = String(ui: "\(me.base) 已前进，落后 \(me.behind) 个提交")
      lines.append(RadarDetailLine(text: text, files: "", help: text))
    }
    if !lines.isEmpty && me.uncommitted {
      lines.append(
        RadarDetailLine(text: String(ui: "含未提交的改动"), files: "", help: String(ui: "冲突检查包括还没提交的改动")))
    }
    return lines
  }
}

/// 冲突 / 落后 in the row's last column, or the whole label (`和 jacob/otter 会冲突`, the session overlay's bar, Figma
/// 142H): only the shape has colour.
struct RadarTagView: View {
  let mark: RadarMark
  var short = true

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: mark.tone == .conflict ? "exclamationmark.octagon" : "arrow.down")
        .font(.caption2)
        .foregroundStyle(mark.tone == .conflict ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
      Group {
        if short { Text(mark.tone == .conflict ? "冲突" : "落后") } else { Text(verbatim: mark.label).lineLimit(1) }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .help(Text(verbatim: mark.detail))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: mark.detail))
  }
}

/// A detail line under the selected row.
struct RadarLineView: View {
  let line: RadarDetailLine

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(verbatim: line.text).font(.caption)
      if !line.files.isEmpty {
        Text(verbatim: line.files)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .help(Text(verbatim: line.help))
  }
}
