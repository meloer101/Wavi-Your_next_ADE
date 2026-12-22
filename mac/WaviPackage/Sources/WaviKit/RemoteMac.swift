// 设置 · 手机 and the window's part in 手机远程 (PRD F22): the pure parts of src/main/remote/index.ts. Which of the
// Mac's addresses a phone can reach (`addresses`, `inRange`), the Mac's name (`scutil --get ComputerName`, else the
// host name), the MagicDNS name from `tailscale status --json`, the `RemoteStatus` 设置 · 手机 shows, what the phone hands
// the window that owns a session (`RemoteWindowCommand` of src/shared/remote.ts) with how long the window has to
// answer (`SLOW_WINDOW_MS`), and the request handler's texts. WaviCore's RemoteService runs them. Replayed against
// Vectors/remote-index.json (src/main/remote/index.vectors.test.ts).

import Foundation

/// One of the Mac's addresses (an entry of Node's `os.networkInterfaces()`).
public struct NetworkAddress: Hashable, Sendable {
  public var address: String
  public var ipv4: Bool
  /// A loopback address.
  public var isInternal: Bool

  public init(address: String, ipv4: Bool, isInternal: Bool) {
    self.address = address
    self.ipv4 = ipv4
    self.isInternal = isInternal
  }
}

/// Where a phone can reach the Mac.
public struct RemoteAddress: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case tailscale, lan
  }

  public var kind: Kind
  /// What 设置 · 手机 shows: a MagicDNS name or an IP (with the port on a LAN).
  public var host: String
  public var url: String

  public var json: OrderedJSON {
    .fields([("kind", .string(kind.rawValue)), ("host", .string(host)), ("url", .string(url))])
  }
}

/// A paired phone as 设置 · 手机 lists it.
public struct RemoteDeviceRow: Hashable, Sendable {
  public var id: String
  public var name: String
  public var lastSeenAt: Double?
  public var online: Bool

  public var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("name", .string(name)), ("lastSeenAt", lastSeenAt.map(OrderedJSON.number) ?? .null),
      ("online", .bool(online)),
    ])
  }
}

/// The pairing code 设置 · 手机 shows, with what its QR code holds.
public struct RemotePairing: Hashable, Sendable {
  public var code: String
  public var expiresAt: Double
  /// `wavi://pair?d=…`.
  public var link: String

  public var json: OrderedJSON {
    .fields([("code", .string(code)), ("expiresAt", .number(expiresAt)), ("link", .string(link))])
  }
}

/// 设置 · 手机 (Figma 45K).
public struct RemoteStatus: Hashable, Sendable {
  /// The port in the settings.
  public var port: Int
  /// The server is accepting connections.
  public var listening: Bool
  /// Why it is not (port taken, …); English, for logs and the tooltip.
  public var error: String?
  public var addresses: [RemoteAddress]
  public var pairing: RemotePairing?
  /// Too many wrong codes were tried: no code until 换一个.
  public var pairingLocked: Bool
  public var devices: [RemoteDeviceRow]

  public var json: OrderedJSON {
    .fields([
      ("port", .number(Double(port))), ("listening", .bool(listening)), ("error", error.map(OrderedJSON.string)),
      ("addresses", .array(addresses.map(\.json))), ("pairing", pairing?.json ?? .null),
      ("pairingLocked", .bool(pairingLocked)), ("devices", .array(devices.map(\.json))),
    ])
  }
}

/// What the server tells `RemoteStatus` about itself; nil fields while it is not running.
public struct RemoteServerFacts: Sendable {
  public var listening: Bool
  /// The port it listens on.
  public var runningPort: Int?
  /// The current code, when one is shown (asked for, or already showing and not expired) and pairing is not locked.
  public var code: (code: String, expiresAt: Double)?
  public var pairingLocked: Bool
  public var online: Set<String>

  public init(
    listening: Bool, runningPort: Int?, code: (code: String, expiresAt: Double)?, pairingLocked: Bool,
    online: Set<String>
  ) {
    self.listening = listening
    self.runningPort = runningPort
    self.code = code
    self.pairingLocked = pairingLocked
    self.online = online
  }
}

/// What the phone asks the window that owns a session (or the main window) to do.
public enum RemoteWindowCommand: Hashable, Sendable {
  /// `paths`: the photos and files, already files (HEIC turned into JPEG).
  case send(session: String, text: String, paths: [String])
  case interrupt(session: String)
  /// Empty `base` / `branch` / `prompt` / `model` are left out (`newSession(from:paths:)`); `paths`: the first
  /// message's photos and files, already files (the request's own `photos` are dropped).
  case newSession(RemoteNewSession, paths: [String])
  case agentModels(agent: CliAgent)
  case exits(session: String)
  case ship(session: String, action: RemoteShipAction)
  case archive(session: String)
  case setSetting(session: String, kind: SettingKind, value: String)
  /// The phone opened the session: it counts as shown, so a restored one starts (its 会话设置 come from the agent).
  case open(session: String)
  case terminalKey(session: String, key: TerminalKey)
  case terminalScroll(session: String, rows: Int)
  /// Starts a GUI session's agent again, after it could not start or ended.
  case restart(session: String)
  case markRead(session: String)
  case rename(session: String, title: String)
  case showOnMac(session: String)
  case archived
  case restore(worktree: String)
  /// A GUI session's / 命令, as its agent reported them.
  case commands(session: String)
  /// 让 <agent> 审阅改动: a new session of `agent` in the session's worktree, sent its review.
  case review(session: String, agent: CliAgent)

  /// The command for the phone's 新建会话: what the phone left empty is not passed on.
  public static func newSession(from request: RemoteNewSession, paths: [String] = []) -> RemoteWindowCommand {
    var request = request
    func kept(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
    request.base = kept(request.base)
    request.branch = kept(request.branch)
    request.prompt = kept(request.prompt)
    request.model = kept(request.model)
    request.photos = []
    return .newSession(request, paths: paths)
  }

  /// How long the window has to answer (`SLOW_WINDOW_MS`, else `Remote.Limits.windowAnswerMs`): 归档 runs the
  /// repository's archive script and 恢复 checks its snapshot out again, an exit's preflight may ask GitHub, a send to
  /// a session that has not started waits for its agent, and a worktree start (a PR's head fetched, `git worktree add`,
  /// the setup script) can outlast the default — the phone must not be told it failed while the window goes on.
  public var timeoutMs: Int {
    switch self {
    case .agentModels, .exits, .ship, .send, .setSetting: 30_000
    case .archive, .restore: 120_000
    case .newSession, .review: 60_000
    case .interrupt, .open, .restart, .terminalKey, .terminalScroll, .markRead, .rename, .showOnMac, .archived,
      .commands:
      Remote.Limits.windowAnswerMs
    }
  }
}

/// The phone request handler's answers that are not data.
public enum RemoteHandlerText: Hashable, Sendable {
  case noWindow, slow, noSession, photoNotSaved, handled, answered, terminalOnly, noOption, noProject, notRepo, noBase
  case noSchedule, scheduleNotSaved, settingNotSaved, instructionChanged, fileNotSaved, folderUnreadable, fileUnreadable

  public func text(_ lang: Lang) -> String {
    switch self {
    case .noWindow: localized("Mac 上没有窗口打开这个会话", lang)
    case .slow: localized("Mac 上的 Wavi 没有及时响应", lang)
    case .noSession: localized("会话不存在", lang)
    case .photoNotSaved: localized("照片没能保存", lang)
    case .handled: localized("已经在终端里处理了", lang)
    case .answered: localized("已经在终端里回答了", lang)
    case .terminalOnly: localized("这个问题现在只能在终端里回答", lang)
    case .noOption: localized("这个请求没有这个选项", lang)
    case .noProject: localized("项目不存在", lang)
    case .notRepo: localized("不是 git 仓库", lang)
    case .noBase: localized("没有可对比的基线分支", lang)
    case .noSchedule: localized("定时任务不存在", lang)
    case .scheduleNotSaved: localized("定时任务没能保存", lang)
    case .settingNotSaved: localized("设置没能保存", lang)
    case .instructionChanged: localized("这份文件在 Mac 上改过了，重新打开再改", lang)
    case .fileNotSaved: localized("没能写入这个文件", lang)
    case .folderUnreadable: localized("读不到这个文件夹", lang)
    case .fileUnreadable: localized("读不到这个文件", lang)
    }
  }
}

extension Remote {
  /// Where the Tailscale CLI may be (only read, never configured), in the order they are tried.
  public static let tailscaleCandidates = [
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale",
  ]
  /// The MagicDNS name is read again at most this often.
  public static let tailscaleRefreshMs = 60_000.0
  /// Each pass of the window's session list reaches the phones this long after the last change.
  public static let sessionsDebounceMs = 250

  /// `inRange`: whether the dotted IPv4 `ip` is in `prefix`/`bits` (a part that is not a number counts as 0).
  static func inRange(_ ip: String, _ prefix: [Int], _ bits: Int) -> Bool {
    let parts = ip.jsSplit(".").map { Int($0) ?? 0 }
    var left = bits
    var i = 0
    while i < 4 && left > 0 {
      let take = min(8, left)
      let mask = (0xFF << (8 - take)) & 0xFF
      let part = i < parts.count ? parts[i] : 0
      let want = i < prefix.count ? prefix[i] : 0
      if part & mask != want & mask { return false }
      left -= take
      i += 1
    }
    return true
  }

  /// `addresses`: the Mac's IPv4 addresses a phone can reach on `port`: Tailscale's (100.64/10, shown by its MagicDNS
  /// name when known) first, then the private LAN ones (10/8, 172.16/12, 192.168/16); loopback and the rest are left
  /// out.
  public static func addresses(_ interfaces: [NetworkAddress], port: Int, tailscaleName: String?) -> [RemoteAddress] {
    var tailscale: [RemoteAddress] = []
    var lan: [RemoteAddress] = []
    for a in interfaces where a.ipv4 && !a.isInternal {
      let url = "ws://\(a.address):\(port)"
      if inRange(a.address, [100, 64], 10) {
        tailscale.append(RemoteAddress(kind: .tailscale, host: tailscaleName ?? a.address, url: url))
      } else if inRange(a.address, [10], 8) || inRange(a.address, [172, 16], 12) || inRange(a.address, [192, 168], 16) {
        lan.append(RemoteAddress(kind: .lan, host: "\(a.address):\(port)", url: url))
      }
    }
    return tailscale + lan
  }

  /// The MagicDNS name in `tailscale status --json` (`Self.DNSName`, its trailing dot dropped): `.some(nil)` when the
  /// JSON names none, nil when the output is not JSON (the name known before stays).
  public static func tailscaleName(statusJSON: String) -> String?? {
    guard let json = OrderedJSON.parse(statusJSON) else { return nil }
    guard let name = json.object?["Self"]?.object?["DNSName"]?.string, !name.isEmpty else { return .some(nil) }
    return .some(name.jsEnds(with: ".") ? JSText.string(name.utf16.dropLast()) : name)
  }

  /// The host name without `.local` (`hostname().replace(/\.local$/, '')`).
  public static func macName(hostName: String) -> String {
    hostName.jsEnds(with: ".local") ? JSText.string(hostName.utf16.dropLast(6)) : hostName
  }

  /// `scutil --get ComputerName`'s answer, trimmed and at most 80 units; nil when it printed nothing.
  public static func computerName(scutil stdout: String) -> String? {
    let name = stdout.jsTrimmed
    return name.isEmpty ? nil : name.jsSlice(0, 80)
  }

  /// `status`: 设置 · 手机 from the settings' port, the server's facts and the paired devices. The pairing link names
  /// the Mac, the URLs it listens on and its public key.
  public static func status(
    port: Int, error: String?, server: RemoteServerFacts?, interfaces: [NetworkAddress], tailscaleName: String?,
    macName: String, key: String, devices: [StoredDevice]
  ) -> RemoteStatus {
    let listening = server?.listening == true && server?.runningPort != nil
    let list =
      listening ? addresses(interfaces, port: server?.runningPort ?? 0, tailscaleName: tailscaleName) : []
    let online = server?.online ?? []
    var pairing: RemotePairing?
    if listening, let code = server?.code {
      let offer = PairingOffer(name: macName, urls: list.map(\.url), code: code.code, key: key)
      pairing = RemotePairing(code: code.code, expiresAt: code.expiresAt, link: pairingLink(offer))
    }
    return RemoteStatus(
      port: port, listening: listening, error: error, addresses: list, pairing: pairing,
      pairingLocked: listening && server?.pairingLocked == true,
      devices: devices.map {
        RemoteDeviceRow(id: $0.id, name: $0.name, lastSeenAt: $0.lastSeenAt, online: online.contains($0.id))
      })
  }
}

// MARK: - 看板 · 任务 (PRD F24, Figma E6)

extension Schedule {
  /// Runs of a task the phone gets: 看板 · 任务's 最近运行 lists the newest across tasks.
  public static let remoteRuns = 5

  /// The task as the phone gets it (`RemoteSchedule` of src/shared/remote.ts): its sheet's fields, whether it paused
  /// itself after failures, `next` (ms; absent when it will not run again) and its newest runs in the Mac's words.
  public func remoteJSON(next: Double?, lang: Lang) -> OrderedJSON {
    let draft = ScheduleDraft(
      name: name, enabled: enabled, action: action, prompt: prompt, timing: timing, until: until, missed: missed)
    guard case .object(var object) = draft.json else { return draft.json }
    object["id"] = .string(id)
    if pausedByFailures { object["paused"] = .bool(true) }
    if let next { object["next"] = .number(next) }
    object["runs"] = .array(
      runs.prefix(Self.remoteRuns).map { run in
        .fields([
          ("planned", .number(run.planned)), ("at", .number(run.at)), ("outcome", .string(run.outcome.rawValue)),
          ("text", .string(ScheduleLabels.run(run, lang: lang))), ("sessionId", run.sessionId.map { .string($0) }),
        ])
      })
    return .object(object)
  }
}

// MARK: - 领取规则 (PRD F26, Figma F12 / F13)

extension IssueWatch {
  /// The 权限 the Mac's settings row offers for the draft's agent in its 界面 (nil: 默认).
  public static func permissionLevels(_ draft: IssueWatchProjectDraft) -> [GuiPermission?] {
    draft.ui == .gui
      ? AgentLaunch.guiPermissionLevels(draft.agent)
      : (AgentLaunch.cliPermissionHasDefault(draft.agent) ? [nil] : []) + AgentLaunch.cliPermissionLevels(draft.agent)
  }

  /// One project's row of 领取规则 (`RemoteIssueProject`): its draft (the Mac pane's defaults while never set), what its
  /// last check found, the claims of today and whether the daily cap is reached, and the 权限 its agent offers in its
  /// 界面 (no `value`: 默认).
  public static func remoteProject(
    _ id: String, _ state: IssueWatchState, now: Double, timeZone: TimeZone, lang: Lang
  ) -> OrderedJSON {
    let draft =
      state.projects.first { $0.projectId == id }?.draft
      ?? IssueWatchProjectDraft(enabled: false, mode: .members, label: defaultLabel, agent: .claude, ui: .cli)
    var fields: [(String, OrderedJSON?)] = [("project", .string(id)), ("draft", draft.json)]
    switch state.scans[id] {
    case .ok(let repo): fields += [("github", .string("ok")), ("repo", .string("\(repo.owner)/\(repo.name)"))]
    case .notGitHub: fields.append(("github", .string("not-github")))
    case .error(let message): fields += [("github", .string("error")), ("error", .string(message))]
    case .idle, nil: fields.append(("github", .string("unknown")))
    }
    let permissions = permissionLevels(draft).map { level in
      OrderedJSON.fields([
        ("value", level.map { .string($0.rawValue) }), ("label", .string(level?.label(lang) ?? localized("默认", lang))),
      ])
    }
    fields += [
      ("today", .number(Double(claimsToday(state.issues, projectId: id, now: now, timeZone: timeZone)))),
      (
        "full",
        .bool(dailyCapReached(state.issues, settings: state.settings, projectId: id, now: now, timeZone: timeZone))
      ),
      ("permissions", .array(permissions)),
    ]
    return .fields(fields)
  }
}
