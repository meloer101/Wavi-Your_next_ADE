// The account's plan usage per vendor (PRD F11), the file side of src/main/hooks/usage-store.ts and the glue in
// src/main/hooks/index.ts (createUsageStore, createPollers). Any session's reading is the whole account's, so it goes
// to every window, and it is kept in `<userData>/plan-usage.json` so a header can show it before a new session's first
// turn (and after a restart); the alerts already announced are kept in `usage-alerts.json`. The merge and the alert
// rules are WaviKit's PlanUsageState (PlanUsage.swift).
import Foundation
import Synchronization
import WaviKit

/// Holds the merged figures, writes the two files and says what changed. Thread-safe.
public final class PlanUsageStore: Sendable {
  public static let usageFileName = "plan-usage.json"
  public static let marksFileName = "usage-alerts.json"

  private let state: Mutex<PlanUsageState>
  private let usagePath: String
  private let marksPath: String
  private let now: @Sendable () -> Double
  private let onUsage: @Sendable (VendorUsage) -> Void
  private let onAlert: @Sendable (UsageAlert) -> Void
  private let log: @Sendable (String) -> Void

  /// - Parameters:
  ///   - directory: where the two files live (the app's data folder).
  ///   - onUsage: a vendor's merged figures changed (to every window).
  ///   - onAlert: a window crossed 75 / 90 / 100 % (announced once, by one window).
  public init(
    directory: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    onUsage: @escaping @Sendable (VendorUsage) -> Void, onAlert: @escaping @Sendable (UsageAlert) -> Void,
    log: @escaping @Sendable (String) -> Void = { print("[hooks] \($0)") }
  ) {
    usagePath = (directory as NSString).appendingPathComponent(Self.usageFileName)
    marksPath = (directory as NSString).appendingPathComponent(Self.marksFileName)
    // Unreadable: start empty; the next reading rewrites it (at worst one alert level is announced again).
    state = Mutex(PlanUsageState(stored: Self.readJSON(usagePath), marks: Self.readJSON(marksPath)))
    self.now = now
    self.onUsage = onUsage
    self.onAlert = onAlert
    self.log = log
  }

  public func list() -> [VendorUsage] {
    state.withLock { $0.list }
  }

  /// A new reading from a session or the poller, merged into what is held (sessions report out of order).
  public func update(_ reading: VendorUsage) {
    let change = state.withLock { s in
      let change = s.update(reading, now: now())
      // Written under the lock, so two readings never write their files out of order.
      if let text = change.marksFile { write(text, to: marksPath, what: "usage alerts") }
      if let text = change.usageFile { write(text, to: usagePath, what: "plan usage") }
      return change
    }
    for alert in change.alerts { onAlert(alert) }
    if let usage = change.broadcast { onUsage(usage) }
  }

  static func readJSON(_ path: String) -> OrderedJSON? {
    guard let text = try? AtomicFile.read(path) else { return nil }
    return OrderedJSON.parse(text)
  }

  /// `writeFileSync(<file>.<pid>.tmp, text, { mode: 0o600 })` then a rename.
  private func write(_ text: String, to path: String, what: String) {
    let tmp = "\(path).\(getpid()).tmp"
    do {
      guard
        FileManager.default.createFile(
          atPath: tmp, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
      else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      try AtomicFile.rename(from: tmp, to: path)
    } catch {
      log("could not save \(what): \(error)")
    }
  }
}

/// What PlanUsageService tells the windows.
public struct PlanUsageEvents: Sendable {
  /// A vendor's figures: the kept ones whenever they change, and a one-off ask's (shown, not kept).
  public var usage: @Sendable (VendorUsage) -> Void
  public var alert: @Sendable (UsageAlert) -> Void
  /// What an account said when asked.
  public var account: @Sendable (UsageAccount) -> Void
  public var log: @Sendable (String) -> Void

  public init(
    usage: @escaping @Sendable (VendorUsage) -> Void, alert: @escaping @Sendable (UsageAlert) -> Void,
    account: @escaping @Sendable (UsageAccount) -> Void,
    log: @escaping @Sendable (String) -> Void = { print("[usage] \($0)") }
  ) {
    self.usage = usage
    self.alert = alert
    self.account = account
    self.log = log
  }
}

/// The store and the account pollers together, as the TS hooks glue wires them. The TS IPC: `agentGetUsage` → `list()`,
/// `agentRefreshUsage` → `refresh(all:)`, `agentGetUsageAccounts` → `accounts()`; a session's reading → `reading(_:)`,
/// a hook of an on-plan session → `nudge(_:)`.
public final class PlanUsageService: Sendable {
  /// The vendors whose account is asked (USAGE_VENDORS in src/shared/agents.ts).
  public static let vendors: [CliAgent] = [.claude, .codex]

  private let store: PlanUsageStore
  private let pollers: [CliAgent: PlanUsagePoller]
  private let codex: CodexAccountClient?
  /// What each account said when last asked this run, in the order first heard.
  private let accountList = AccountTable()

  /// - Parameter shell: the login shell the CLIs run in; nil asks no account (TS `TR_ACCOUNT_USAGE=off`).
  public convenience init(
    directory: String, shell: AccountShell?, events: PlanUsageEvents,
    now: @escaping @Sendable () -> Double = WallClock.milliseconds
  ) {
    self.init(directory: directory, events: events, now: now, shell: shell, fetch: nil)
  }

  /// `fetch` replaces each vendor's ask of the account (tests); nil asks through `shell`.
  init(
    directory: String, events: PlanUsageEvents, now: @escaping @Sendable () -> Double, shell: AccountShell?,
    fetch: [CliAgent: @Sendable () async -> PollOutcome]?,
    setTimer: @escaping @Sendable (Double, @escaping @Sendable () -> Void) -> @Sendable () -> Void =
      PlanUsagePoller.taskTimer
  ) {
    let observe = PollerTable()
    let store = PlanUsageStore(
      directory: directory, now: now,
      onUsage: { usage in
        observe.poller(usage.vendor)?.observe(usage)
        events.usage(usage)
      }, onAlert: events.alert, log: events.log)
    self.store = store
    // The app-server's pushed updates are the account's own figures, kept like a session's reading.
    let codex = shell.map { CodexAccountClient(shell: $0, onUpdate: { store.update($0) }, now: now) }
    var asks = fetch ?? [:]
    if fetch == nil, let shell, let codex {
      asks[.claude] = { await AccountUsageReader.readClaude(shell: shell, now: now) }
      asks[.codex] = { await codex.read() }
    }
    let accounts = accountList
    var pollers: [CliAgent: PlanUsagePoller] = [:]
    for vendor in Self.vendors {
      guard let ask = asks[vendor] else { continue }
      pollers[vendor] = PlanUsagePoller(
        PlanUsagePollerOptions(
          vendor: vendor, fetch: ask, apply: { store.update($0) }, show: events.usage,
          account: { account in
            accounts.set(account)
            events.account(account)
          }, interval: vendor == .claude ? PlanUsage.claudeInterval : PlanUsage.codexInterval,
          minRefreshGapMs: vendor == .claude ? 60_000 : 15_000, log: events.log, now: now, setTimer: setTimer))
    }
    observe.set(pollers)
    self.pollers = pollers
    self.codex = codex
  }

  /// Used before (held from an earlier run): keep it fresh at the slow pace until a session says more.
  public func start() {
    for usage in store.list() { pollers[usage.vendor]?.start() }
  }

  public func stop() {
    for poller in pollers.values { poller.stop() }
    if let codex { Task { await codex.close() } }
  }

  public func list() -> [VendorUsage] { store.list() }

  public func accounts() -> [UsageAccount] { accountList.list() }

  /// The usage popover (`all` false) or the 额度 page (`all` true) opened: ask the accounts now (each poller keeps its
  /// own minimum gap).
  public func refresh(all: Bool) {
    for vendor in Self.vendors { pollers[vendor]?.refresh(all: all) }
  }

  /// A session's reading of its account (statusLine, rollout).
  public func reading(_ usage: VendorUsage) {
    store.update(usage)
  }

  /// An agent of an on-plan session did something: its vendor's account is in use, so ask about its usage soon.
  public func nudge(_ vendor: CliAgent) {
    pollers[vendor]?.nudge()
  }
}

/// The pollers, filled in after the store whose broadcasts they observe.
private final class PollerTable: Sendable {
  private let pollers = Mutex<[CliAgent: PlanUsagePoller]>([:])

  func set(_ table: [CliAgent: PlanUsagePoller]) { pollers.withLock { $0 = table } }

  func poller(_ vendor: CliAgent) -> PlanUsagePoller? { pollers.withLock { $0[vendor] } }
}

/// What each account said when last asked, in the order first heard (a JS Map).
private final class AccountTable: Sendable {
  private let accounts = Mutex<[UsageAccount]>([])

  func set(_ account: UsageAccount) {
    accounts.withLock { list in
      if let i = list.firstIndex(where: { $0.vendor == account.vendor }) {
        list[i] = account
      } else {
        list.append(account)
      }
    }
  }

  func list() -> [UsageAccount] { accounts.withLock { $0 } }
}
