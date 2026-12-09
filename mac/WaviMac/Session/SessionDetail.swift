// The session screen's content (Figma 138A): the transcript column, 680 wide and centred (600 with the right panel
// open), and the composer floating over its bottom. Both are static stand-ins laid out like 138A; the transcript,
// composer and terminal units replace them.
import SwiftUI

struct SessionDetail: View {
  let inspectorOpen: Bool

  private var columnWidth: CGFloat { inspectorOpen ? 600 : 680 }

  var body: some View {
    ScrollView {
      TranscriptPlaceholder()
        .frame(maxWidth: columnWidth)
        .padding(.top, 24)
        .padding(.bottom, 120)
        .frame(maxWidth: .infinity)
    }
    .safeAreaInset(edge: .bottom) {
      ComposerPlaceholder()
        .frame(maxWidth: columnWidth)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }
    // Without an explicit zero minimum the split view sized this column past the window once a panel took part of it,
    // clipping the sidebar by about 17 pt (measured with the system inspector; a List-backed detail did not do it).
    .frame(minWidth: 0, maxWidth: .infinity)
  }
}

/// 138A's transcript as fixed content: agent text, a step summary, your message with two files, tool rows, a diff and
/// the task list.
private struct TranscriptPlaceholder: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      AgentText(text: "我先看一下现在的登录和会话是怎么存 token 的。")
      StepLine(symbol: "document", verb: "读取了 6 个文件，搜索了 3 次", target: nil, disclosure: true)
      HStack {
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 6) {
          HStack(spacing: 6) {
            FileChip(name: "auth-spec.pdf")
            FileChip(name: "safari-cookie.har")
          }
          Text(verbatim: "刷新接口也改成读 cookie，改完跑一遍 auth 的测试")
            .font(.system(size: 13))
            .lineSpacing(3)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(.fill.quinary, in: .rect(cornerRadius: 16))
        }
      }
      AgentText(text: "刷新接口在 server/auth/refresh.ts，先改它：")
      VStack(alignment: .leading, spacing: 4) {
        StepLine(symbol: "document", verb: "读取", target: "server/auth/session.ts")
        StepLine(symbol: "pencil", verb: "编辑", target: "server/auth/refresh.ts")
      }
      DiffPlaceholder()
      HStack(spacing: 8) {
        StatusGlyph(status: .running)
        Text(verbatim: "运行").foregroundStyle(.secondary).font(.system(size: 13))
        Text(verbatim: "pnpm vitest run server/auth").font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      TaskListPlaceholder()
    }
  }
}

private struct AgentText: View {
  let text: String

  var body: some View {
    Text(verbatim: text)
      .font(.system(size: 13))
      .lineSpacing(3)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct StepLine: View {
  let symbol: String
  let verb: String
  let target: String?
  var disclosure = false

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: symbol)
        .font(.system(size: 12))
        .frame(width: 16, height: 16)
      Text(verbatim: verb).font(.system(size: 13))
      if let target {
        Text(verbatim: target).font(.system(size: 12, design: .monospaced))
      }
      if disclosure {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
      }
    }
    .foregroundStyle(.secondary)
  }
}

private struct FileChip: View {
  let name: String

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "document").font(.system(size: 11))
      Text(verbatim: name).font(.system(size: 12, design: .monospaced))
    }
    .padding(.leading, 6)
    .padding(.trailing, 8)
    .padding(.vertical, 3)
    .background(.fill.quinary, in: .rect(cornerRadius: 6))
  }
}

private struct DiffPlaceholder: View {
  private struct Line: Identifiable {
    let id: Int
    let sign: String
    let code: String
  }

  private let lines = [
    Line(id: 0, sign: " ", code: "  const token = sign(user.id)"),
    Line(id: 1, sign: "−", code: "  return { token }"),
    Line(id: 2, sign: "+", code: "  res.cookie('session', token, {"),
    Line(id: 3, sign: "+", code: "    httpOnly: true, secure: true, sameSite: 'lax' })"),
    Line(id: 4, sign: "+", code: "  return { ok: true }"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: "server/auth/refresh.ts")
        Text(verbatim: "+3").foregroundStyle(.green)
        Text(verbatim: "−1").foregroundStyle(.red)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      ForEach(lines) { line in
        HStack(spacing: 0) {
          Text(verbatim: line.sign)
            .foregroundStyle(tint(line.sign) ?? Color(nsColor: .tertiaryLabelColor))
            .frame(width: 22, alignment: .leading)
          Text(verbatim: line.code)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .frame(height: 16)
        .background((tint(line.sign) ?? .clear).opacity(0.12))
      }
    }
    .font(.system(size: 12, design: .monospaced))
    .padding(.bottom, 4)
    .clipShape(.rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
  }

  private func tint(_ sign: String) -> Color? {
    switch sign {
    case "+": .green
    case "−": .red
    default: nil
    }
  }
}

private struct TaskListPlaceholder: View {
  private struct Item: Identifiable {
    let id: Int
    let status: SessionStatus
    let text: String
  }

  private let items = [
    Item(id: 0, status: .done, text: "登录接口改成 Set-Cookie"),
    Item(id: 1, status: .done, text: "删掉 session.ts 里的 localStorage"),
    Item(id: 2, status: .running, text: "跑 auth 测试并修失败的用例"),
    Item(id: 3, status: .idle, text: "确认 Safari 的 SameSite 行为"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Text("任务").fontWeight(.semibold)
        Text(verbatim: "2 / 4").foregroundStyle(.secondary)
      }
      ForEach(items) { item in
        HStack(spacing: 8) {
          StatusGlyph(status: item.status)
          Text(verbatim: item.text)
            .foregroundStyle(style(item.status))
        }
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.fill.quinary, in: .rect(cornerRadius: 12))
  }

  private func style(_ status: SessionStatus) -> HierarchicalShapeStyle {
    switch status {
    case .done: .tertiary
    case .idle: .secondary
    case .running, .waiting: .primary
    }
  }
}

/// 138A's composer as a fixed stand-in: the field, then attach · model · effort · mode, the context ring and stop.
private struct ComposerPlaceholder: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("回复")
        .font(.system(size: 13))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 7)
        .padding(.bottom, 4)
      HStack(spacing: 2) {
        Button {
        } label: {
          Image(systemName: "plus").frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        ComposerPicker {
          AgentMark(agent: .claude)
          Text(verbatim: "Opus 5.5")
        }
        ComposerPicker {
          Image(systemName: "gauge.with.needle")
          Text("高")
        }
        ComposerPicker {
          Image(systemName: "checkmark.shield")
          Text("自动")
        }
        Spacer(minLength: 0)
        ZStack {
          Circle().stroke(.quaternary, lineWidth: 2)
          Circle().trim(from: 0, to: 0.3).stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
        .padding(2)
        Button {
        } label: {
          Image(systemName: "stop.fill")
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .padding(.leading, 8)
      }
      .font(.system(size: 13))
    }
    .padding(.horizontal, 10)
    .padding(.top, 14)
    .padding(.bottom, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }
}

private struct ComposerPicker<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 4) {
      content
      Image(systemName: "chevron.up.chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }
}
