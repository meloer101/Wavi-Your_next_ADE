// Archive (PRD F15, Figma 16D): the port of src/shared/archive.ts (PRD §6.21) — what keeps a worktree from being
// archived, the snapshot ref's name, the 历史 row's age — and the pure parts of src/main/archive.ts (the restore
// request, which commit a recreated folder starts at, its texts). The git half is WaviCore's ArchiveService.
// Vectors: Tests/WaviKitTests/Vectors/archive.json.

/// The existing script approval's answer for the `archive` script.
public enum ArchiveScriptApproval: String, Hashable, Sendable {
  case approved, declined, none
}

public enum ArchiveCaptureResult: Hashable, Sendable {
  case captured(commit: String)
  case failed(message: String)
}

public struct ArchiveRestoreRequest: Hashable, Sendable {
  /// The project's root (a workspace project).
  public var root: String
  /// Where the worktree lives (or lived).
  public var worktree: String
  public var branch: String
  public var id: String

  public init(root: String, worktree: String, branch: String, id: String) {
    self.root = root
    self.worktree = worktree
    self.branch = branch
    self.id = id
  }
}

public enum ArchiveRestoreResult: Hashable, Sendable {
  case restored
  case failed(message: String)
}

/// A refused archive request; `message` is the TS `Error` message (English, as the TS throws it).
public struct ArchiveRequestError: Error, Hashable, Sendable, CustomStringConvertible {
  public var message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}

/// archive.ts (main)'s texts.
public struct ArchiveText: Sendable {
  public let lang: Lang
  public init(_ lang: Lang) { self.lang = lang }

  public var notListed: String { localized("它已经不在 git worktree 列表里", lang) }
  public var isMain: String { localized("项目主目录不能归档", lang) }
  public var gone: String { localized("文件夹已经不在了，归档时的记录也找不到", lang) }
  public func occupied(_ path: String) -> String { localized("\(path) 已经被别的文件占用", lang) }
}

public enum Archive {
  /// archive.ts / archive-ref.ts: every git call's timeout.
  public static let gitTimeoutMs = 60_000
  static let maxPath = 4096

  /// Why this worktree cannot be archived now (Figma 16D, second frame); nil when it can. `sessions`: the statuses of
  /// the worktree's sessions.
  public static func archiveBlocker(_ sessions: [SessionStatus], isMain: Bool, lang: Lang) -> String? {
    if isMain { return localized("项目主目录不能归档", lang) }
    if sessions.contains(where: { $0 == .running || $0 == .needsYou }) {
      return localized("会话还在运行，先停下来再归档", lang)
    }
    return nil
  }

  /// `refs/wavi/archive/<id>`; nil when `id` could escape the namespace (`^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$`, no `..`,
  /// no `.lock` or `.` at the end).
  public static func archiveRefName(_ id: String) -> String? {
    guard
      JSCheck.matches(
        id, first: JSCheck.isAlnum, rest: { JSCheck.isAlnum($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D },
        maxRest: 80),
      !id.jsIncludes(".."), !id.jsEnds(with: ".lock"), !id.jsEnds(with: ".")
    else { return nil }
    return "refs/wavi/archive/\(id)"
  }

  /// A fresh archive id: time first (base 36), so refs sort by when they were made. `random` in [0, 1).
  public static func newArchiveId(now: Int, random: Double) -> String {
    "\(String(now, radix: 36))-\(String(Int((random * 0xffffff).rounded(.down)), radix: 36))"
  }

  /// Every session that lives in these worktree records: archive stops them all (none is running, see
  /// archiveBlocker).
  public static func sessionIdsToStop(_ sessions: [(id: String, worktreeId: String)], worktreeIds: [String]) -> [String]
  {
    let ids = Set(worktreeIds.map(\.jsKey))
    return sessions.filter { ids.contains($0.worktreeId.jsKey) }.map(\.id)
  }

  /// `approved` runs the command; `declined` and `none` skip it. Either way the caller continues with the snapshot and
  /// hiding the worktree.
  public static func shouldRunArchiveScript(_ approval: ArchiveScriptApproval) -> Bool { approval == .approved }

  /// "3 天前归档" — the 历史 row's age.
  public static func archivedAgo(at: Double, now: Double, lang: Lang) -> String {
    let elapsed = (now - at) / 60_000
    // A time that is not a finite number reads as just now (the TS would print NaN).
    let minutes = elapsed.isFinite ? max(0, Int(elapsed.rounded(.down))) : 0
    if minutes < 1 { return localized("刚刚归档", lang) }
    if minutes < 60 { return localized("\(minutes) 分钟前归档", lang) }
    let hours = minutes / 60
    if hours < 24 { return localized("\(hours) 小时前归档", lang) }
    let days = hours / 24
    // English says "1 day" / "n days"; the catalog has no plural rules, so one day is its own key.
    return days == 1 ? localized("1 天前归档", lang) : localized("\(days) 天前归档", lang)
  }

  // MARK: - archive.ts (main)'s pure parts

  /// `typeof v === 'string' && v.length <= 4096 && !v.includes('\0') && isAbsolute(v) && normalize(v) === v`.
  public static func isPath(_ value: JSONValue?) -> String? {
    guard let s = value?.string, s.utf16.count <= maxPath, !s.utf16.contains(0), NodePath.isAbsolute(s),
      NodePath.normalize(s).jsEquals(s)
    else { return nil }
    return s
  }

  /// `safeId`: the id when it makes a safe ref name.
  public static func safeId(_ value: JSONValue?) throws(ArchiveRequestError) -> String {
    guard let id = value?.string, archiveRefName(id) != nil else { throw ArchiveRequestError("invalid archive id") }
    return id
  }

  /// The restore request as main accepts it, or the TS error (`invalid request`, `invalid path`, `invalid branch`,
  /// `invalid archive id`). An array passes the first check (`typeof [] === 'object'`) and has no fields.
  public static func parseRestoreRequest(_ raw: JSONValue?) throws(ArchiveRequestError) -> ArchiveRestoreRequest {
    let fields: [String: JSONValue]
    switch raw {
    case .object(let o)?: fields = o
    case .array?: fields = [:]
    default: throw ArchiveRequestError("invalid request")
    }
    guard let root = isPath(fields["root"]), let worktree = isPath(fields["worktree"]) else {
      throw ArchiveRequestError("invalid path")
    }
    guard let branch = fields["branch"]?.string, !branch.isEmpty, branch.utf16.count <= 255,
      !branch.jsStarts(with: "-"), !branch.utf16.contains(0)
    else { throw ArchiveRequestError("invalid branch") }
    return ArchiveRestoreRequest(root: root, worktree: worktree, branch: branch, id: try safeId(fields["id"]))
  }

  /// Where a recreated folder starts, from `git log -1 --format=%s%x00%P <commit>`: a dirty snapshot is a stash-shaped
  /// `wavi-archive` commit whose first parent is the HEAD it was taken on (its state is put back after); a clean one is
  /// that HEAD itself.
  public static func restoreStart(logOutput: String, commit: String) -> (dirty: Bool, startAt: String) {
    let fields = logOutput.jsTrimmed.jsSplit("\0")
    let subject = fields[0]
    let parents = fields.count > 1 ? fields[1].jsSplit(" ") : nil
    let firstParent = parents?.first
    let dirty = subject == "wavi-archive" && (parents?.count ?? 0) >= 2 && firstParent != nil
    return (dirty, dirty ? firstParent! : commit)
  }
}
