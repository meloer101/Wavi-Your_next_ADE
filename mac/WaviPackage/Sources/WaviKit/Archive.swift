// Archive (PRD F15, Figma 16D): what keeps a worktree from being archived. The part of src/shared/archive.ts the git
// button reads (its 归档 item); the snapshot ref and the 历史 row's age are not ported yet.

public enum Archive {
  /// Why this worktree cannot be archived now (Figma 16D, second frame); nil when it can. `sessions`: the statuses of
  /// the worktree's sessions.
  public static func archiveBlocker(_ sessions: [SessionStatus], isMain: Bool, lang: Lang) -> String? {
    if isMain { return localized("项目主目录不能归档", lang) }
    if sessions.contains(where: { $0 == .running || $0 == .needsYou }) {
      return localized("会话还在运行，先停下来再归档", lang)
    }
    return nil
  }
}
