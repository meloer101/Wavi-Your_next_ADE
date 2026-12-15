// 设置 · 额度's token statistics (PRD F11, Figma 142J; settings/usage/UsageStats.tsx): the KPIs, the daily or monthly
// bars stacked by agent, the past year's heatmap and the share by project. Monochrome: agents are told apart by steps of
// the label colour, never hue. Every agent counts from its own oldest log; a bar before any log is left blank (its label
// stays), a heat cell before any log is an empty frame. Words and numbers are WaviKit's UsageLabels.
import SwiftUI
import WaviKit

struct UsageStatsSection: View {
  let view: UsageView
  let heat: Heatmap
  let lang: Lang

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      UsageKpis(view: view, lang: lang)
      UsageChart(view: view, lang: lang)
      UsageHeatmap(heat: heat, lang: lang)
      ProjectShares(view: view, lang: lang)
    }
    .padding(.top, 4)
  }
}

/// The tone of each agent's part, in the order of the agents' shares (most used first).
private let tones: [Double] = [1, 0.55, 0.3, 0.16]

private func tone(_ order: [StatsAgent], _ agent: StatsAgent) -> Double {
  tones[min(order.firstIndex(of: agent) ?? tones.count - 1, tones.count - 1)]
}

/// Token · API 等价 · 会话 · 连续使用, four columns (Figma 142J KPI row).
private struct UsageKpis: View {
  let view: UsageView
  let lang: Lang

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(UsageLabels.kpis(view, lang: lang), id: \.label) { kpi in
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: kpi.label).font(.system(size: 11)).foregroundStyle(.secondary)
          HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(verbatim: kpi.num).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            if !kpi.unit.isEmpty {
              Text(verbatim: kpi.unit).font(.system(size: 11)).foregroundStyle(.secondary)
            }
          }
          Text(verbatim: kpi.sub.isEmpty ? " " : kpi.sub)
            .font(.system(size: 11))
            .foregroundStyle(kpi.change ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
      }
    }
  }
}

/// 每天 · token (每月 for a year or all): one bar per day or month, its parts by agent, a legend, the axis's top, half
/// and 0, a label under every 7th day (and 今天).
private struct UsageChart: View {
  let view: UsageView
  let lang: Lang

  private static let plot: CGFloat = 96

  var body: some View {
    let order = view.byAgent.map(\.agent)
    let max = UsageLabels.niceMax(view.bars.map(\.tokens).max() ?? 0)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(view.unit == .day ? "每天 · token" : "每月 · token").font(.system(size: 13, weight: .semibold))
        Spacer()
        HStack(spacing: 10) {
          ForEach(order, id: \.self) { agent in
            HStack(spacing: 4) {
              RoundedRectangle(cornerRadius: 1.5).fill(.primary.opacity(tone(order, agent))).frame(width: 8, height: 8)
              Text(verbatim: agent.agent.spec.label)
              if let start = view.startsInPeriod.first(where: { $0.agent == agent }) {
                Text(verbatim: UsageLabels.startLabel(start.at, lang: lang)).foregroundStyle(.tertiary)
              }
            }
          }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
      }
      HStack(alignment: .top, spacing: 6) {
        VStack(alignment: .leading) {
          Text(verbatim: UsageLabels.axisLabel(max, lang: lang))
          Spacer()
          Text(verbatim: UsageLabels.axisLabel(max / 2, max: max, lang: lang))
          Spacer()
          Text(verbatim: "0")
        }
        .font(.system(size: 9))
        .foregroundStyle(.tertiary)
        .frame(height: Self.plot)
        .frame(minWidth: 24, alignment: .leading)
        VStack(spacing: 4) {
          ZStack(alignment: .bottom) {
            Rectangle().fill(.separator).frame(height: 1)
            if view.firstAt == nil {
              Text("还没有记录").font(.system(size: 12)).foregroundStyle(.tertiary)
                .frame(maxHeight: .infinity)
            }
            HStack(alignment: .bottom, spacing: view.bars.count > 12 ? 3 : 8) {
              ForEach(Array(view.bars.enumerated()), id: \.offset) { _, bar in
                stack(bar, order: order, max: max)
              }
            }
          }
          .frame(height: Self.plot)
          HStack(spacing: view.bars.count > 12 ? 3 : 8) {
            ForEach(Array(view.bars.indices), id: \.self) { i in
              Text(verbatim: UsageLabels.barLabel(view, i, lang: lang))
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize()
                .frame(maxWidth: .infinity)
            }
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(view.unit == .day ? "每天 · token" : "每月 · token"))
  }

  /// One bar: blank before any log, else its agents' parts from the most used at the bottom.
  private func stack(_ bar: UsageBar, order: [StatsAgent], max: Double) -> some View {
    VStack(spacing: 0) {
      if !bar.noRecord {
        ForEach(order.reversed().filter { (bar.perAgent[$0] ?? 0) > 0 }, id: \.self) { agent in
          Rectangle()
            .fill(.primary.opacity(tone(order, agent)))
            .frame(height: Self.plot * (bar.perAgent[agent] ?? 0) / max)
        }
      }
    }
    .frame(maxWidth: .infinity)
    .clipShape(.rect(topLeadingRadius: 1.5, topTrailingRadius: 1.5))
    .help(Text(verbatim: UsageStats.formatTokens(bar.tokens, lang: lang)))
  }
}

/// 过去一年: a column per week, Monday on top, five levels of the label colour; its facts at the top right.
private struct UsageHeatmap: View {
  let heat: Heatmap
  let lang: Lang

  private static let cell: CGFloat = 9
  private static let gap: CGFloat = 2

  var body: some View {
    let weeks = Int((Double(heat.days.count) / 7).rounded(.up))
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("过去一年").font(.system(size: 13, weight: .semibold))
        Spacer()
        HStack(spacing: 12) {
          ForEach(UsageLabels.heatFacts(heat, lang: lang), id: \.self) { Text(verbatim: $0) }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
      }
      HStack(alignment: .top, spacing: 6) {
        VStack(alignment: .leading, spacing: Self.gap) {
          Text(verbatim: " ").font(.system(size: 9))
          ForEach(0..<7, id: \.self) { row in
            Text(verbatim: row == 0 ? weekday(0) : row == 2 ? weekday(1) : row == 4 ? weekday(2) : "")
              .font(.system(size: 9))
              .frame(height: Self.cell)
          }
        }
        .foregroundStyle(.tertiary)
        VStack(alignment: .leading, spacing: Self.gap) {
          ZStack(alignment: .leading) {
            ForEach(monthColumns(), id: \.col) { m in
              Text(verbatim: m.label)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize()
                .offset(x: CGFloat(m.col) * (Self.cell + Self.gap))
            }
          }
          .frame(height: 11)
          HStack(alignment: .top, spacing: Self.gap) {
            ForEach(0..<weeks, id: \.self) { week in
              VStack(spacing: Self.gap) {
                ForEach(0..<7, id: \.self) { row in
                  let i = week * 7 + row
                  if i < heat.days.count {
                    cell(heat.days[i])
                  } else {
                    Color.clear.frame(width: Self.cell, height: Self.cell)
                  }
                }
              }
            }
          }
        }
      }
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("过去一年"))
  }

  private func weekday(_ i: Int) -> String {
    (lang == .zh ? ["一", "三", "五"] : ["Mon", "Wed", "Fri"])[i]
  }

  /// A month's label over the week its first day falls in; none closer than three weeks to the one before.
  private func monthColumns() -> [(col: Int, label: String)] {
    var out: [(col: Int, label: String)] = []
    for (i, day) in heat.days.enumerated() {
      guard i == 0 || UsageLabels.monthDay(day.day).hasSuffix("/1") else { continue }
      let col = i / 7
      if let last = out.last, col - last.col < 3 { continue }
      out.append((col, UsageLabels.month(day.day, lang: lang)))
    }
    return out
  }

  private func cell(_ day: HeatDay) -> some View {
    let shape = RoundedRectangle(cornerRadius: 2)
    return Group {
      if let level = day.level {
        // A day without use is the settings groups' fill, a faint lift off the pane (Figma 142J: #2F on #2B, #FA on
        // white); a day before any log keeps the frame (「没有记录」≠「这天没用」) in that colour.
        shape.fill(
          level == 0
            ? AnyShapeStyle(Color(nsColor: SettingsColors.group))
            : AnyShapeStyle(.primary.opacity([0, 0.25, 0.45, 0.7, 0.95][level])))
      } else {
        shape.strokeBorder(Color(nsColor: SettingsColors.group), lineWidth: 1)
      }
    }
    .frame(width: Self.cell, height: Self.cell)
    .help(
      Text(
        verbatim: day.level == nil
          ? String(ui: "\(UsageLabels.monthDayLong(day.day, lang: lang)) · 没有记录")
          : "\(UsageLabels.monthDayLong(day.day, lang: lang)) · \(UsageStats.formatTokens(day.tokens, lang: lang))"))
  }
}

/// 按项目: each project's bar, tokens and share, the rest folded into `其他 N 个`.
private struct ProjectShares: View {
  let view: UsageView
  let lang: Lang

  var body: some View {
    let rows = view.byProject
    let max = Swift.max(0.0001, rows.map(\.share).max() ?? 0)
    VStack(alignment: .leading, spacing: 6) {
      Text("按项目").font(.system(size: 13, weight: .semibold))
      ForEach(rows, id: \.key) { row in
        HStack(spacing: 12) {
          Text(verbatim: name(row.key)).lineLimit(1).frame(width: 120, alignment: .leading)
          GeometryReader { box in
            ZStack(alignment: .leading) {
              // The track is the groups' fill (Figma 142J), as the heatmap's empty days.
              Capsule().fill(Color(nsColor: SettingsColors.group))
              Capsule().fill(.secondary).frame(width: box.size.width * Swift.max(0.02, row.share / max))
            }
          }
          .frame(height: 3)
          Text(verbatim: UsageStats.formatTokens(row.tokens, lang: lang))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 64, alignment: .trailing)
          Text(verbatim: UsageLabels.shareText(row.share))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .frame(width: 36, alignment: .trailing)
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
      }
    }
  }

  private func name(_ key: String) -> String {
    key.hasPrefix("other:") ? String(ui: "其他 \(String(key.dropFirst(6))) 个") : key
  }
}
