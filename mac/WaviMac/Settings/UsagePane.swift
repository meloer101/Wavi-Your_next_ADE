// 设置 · 额度 (Figma 139B / 142J; src/renderer/settings/UsagePane.tsx, PRD F11 · 额度页): the period, then a group per
// plan vendor (Claude Code, Codex) — its windows with their reset and used %, and the tokens the agent's own logs on this
// Mac record for the period — then the statistics of every agent's logs (UsageStatsViews.swift) and 提醒
// (settings.json `alerts.usage`). Opening the page asks every account once (the service keeps its own limits) and scans
// the logs.
import SwiftUI
import WaviCore
import WaviKit

struct UsagePane: View {
  private enum Stats {
    case loading
    case failed
    case ok(UsageDataset)

    var loaded: Bool { if case .ok = self { true } else { false } }
  }

  private struct HeatKey: Equatable {
    let day: Date
    let loaded: Bool
  }

  @State private var period = StatsPeriod.month
  @State private var stats = Stats.loading
  /// The past year's heatmap: made once the logs are read and again each new day, not on every 15 s tick.
  @State private var heat: Heatmap?
  @State private var installed: Set<CliAgent> = []
  @Bindable private var settings = SettingsFile.shared

  private var model: UsageModel { .shared }
  /// The levels as arguments: a literal % in a key would be read as a format.
  private static var alertLabel: LocalizedStringKey { "用到 \("75%")、\("90%") 和用完时通知" }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { timeline in
      let now = timeline.date.timeIntervalSince1970 * 1000
      SettingsPane(title: "额度") {
        VStack(spacing: 0) {
          SettingsRow(label: "统计周期") {
            Picker("统计周期", selection: $period) {
              Text("周").tag(StatsPeriod.week)
              Text("月").tag(StatsPeriod.month)
              Text("年").tag(StatsPeriod.year)
              Text("全部").tag(StatsPeriod.all)
            }
            .pickerStyle(.segmented)
          }
        }
        .padding(.vertical, 4)
        .background(Color(nsColor: SettingsColors.group), in: .rect(cornerRadius: 12))
        let view: UsageView? =
          if case .ok(let data) = stats { UsageStats.usageView(data, period: period, now: now) } else { nil }
        ForEach(vendors(now), id: \.self) { vendor in
          vendorGroup(vendor, view: view, now: now)
        }
        // The token statistics of every agent's logs (Figma 142J).
        if let view, let heat {
          UsageStatsSection(view: view, heat: heat, lang: model.lang)
        }
        SettingsGroup(title: "提醒") {
          SettingsRow(label: Self.alertLabel) {
            Toggle(Self.alertLabel, isOn: alerts).toggleStyle(.switch)
          }
        }
      }
      .task(id: HeatKey(day: Calendar.current.startOfDay(for: timeline.date), loaded: stats.loaded)) {
        if case .ok(let data) = stats { heat = UsageStats.heatmap(data, now: now) }
      }
    }
    #if DEBUG
      .onChange(of: probeRows, initial: true) { _, rows in UsageProbe.pane = rows }
    #endif
    .task {
      // Looking at the page asks every account now, vendors never used here included.
      model.refresh(all: true)
      await settings.load()
      async let found = AgentDetection.detect()
      async let data = model.scanStats()
      installed = await found.agents
      if let data = await data { stats = .ok(data) } else { stats = .failed }
    }
  }

  #if DEBUG
    /// `vendor: tokens` per listed vendor, for UsageCheck.
    private var probeRows: [String] {
      let now = Date().timeIntervalSince1970 * 1000
      let view: UsageView? =
        if case .ok(let data) = stats { UsageStats.usageView(data, period: period, now: now) } else { nil }
      return vendors(now).map { "\($0.rawValue): \(tokens($0, view: view))" }
    }
  #endif

  /// A plan vendor is listed when its CLI is installed or its account said anything; the tightest first.
  private func vendors(_ now: Double) -> [CliAgent] {
    let listed = PlanUsageService.vendors.filter { vendor in
      installed.contains(vendor) || model.usage[vendor] != nil
        || (model.accounts[vendor].map { $0.state != .missing } ?? false)
    }
    return UsageDisplay.orderByTightest(listed, usage: model.usage, now: now)
  }

  private func vendorGroup(_ vendor: CliAgent, view: UsageView?, now: Double) -> some View {
    let status = UsageDisplay.vendorStatus(
      model.usage[vendor], account: model.accounts[vendor], now: now, lang: model.lang)
    return SettingsGroup(title: LocalizedStringKey(vendor.spec.label)) {
      if status.windows.isEmpty, !status.text.isEmpty {
        ValueRow(label: Text(verbatim: status.text)) { EmptyView() }
      }
      ForEach(Array(status.windows.enumerated()), id: \.offset) { _, w in
        WindowRow(vendor: vendor, window: w, now: now, lang: model.lang)
          .padding(.horizontal, 14)
          .frame(height: 36)
      }
      ValueRow(label: periodName) {
        Text(verbatim: tokens(vendor, view: view))
      }
    }
  }

  private var periodName: Text {
    switch period {
    case .week: Text("本周")
    case .month: Text("本月")
    case .year: Text("今年")
    case .all: Text("全部")
    }
  }

  private func tokens(_ vendor: CliAgent, view: UsageView?) -> String {
    switch stats {
    case .loading: return String(ui: "读取中…")
    case .failed: return String(ui: "读取失败")
    case .ok:
      let count = view?.byAgent.first { $0.agent.agent == vendor }?.row.tokens ?? 0
      return "\(UsageStats.formatTokens(count, lang: model.lang)) token"
    }
  }

  /// settings.json `alerts.usage`, written before the switch shows it.
  private var alerts: Binding<Bool> {
    Binding(
      get: { settings.settings.usageAlerts },
      set: { on in
        let patch = OrderedJSON.object(JSONObject([("alerts", .object(JSONObject([("usage", .bool(on))])))]))
        Task { await settings.update(patch) }
      })
  }
}

/// A row with a label made at run time and a value on the right, 36 high like SettingsRow.
private struct ValueRow<Value: View>: View {
  let label: Text
  @ViewBuilder let value: Value

  var body: some View {
    HStack(spacing: 12) {
      label.frame(maxWidth: .infinity, alignment: .leading)
      value.monospacedDigit()
    }
    .font(.system(size: 13))
    .padding(.horizontal, 14)
    .frame(height: 36)
  }
}
