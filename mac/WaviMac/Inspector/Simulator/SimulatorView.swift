// The right panel's iOS 模拟器 view (PRD F17; Figma 138M, states from 76C / 76D; src/renderer/panels/simulator/
// SimulatorView.tsx): one simulator for the window, not per worktree. Under the pane header a pop-up of the devices
// grouped by runtime (Figma 138M), then one of: 需要 Xcode · 选择设备 (the list, 启动 / 打开 on hover) · the screen,
// with the Device Hub row when Xcode 27 holds the device's input. The header carries 主屏幕 and 旋转
// (SimulatorPaneActions).
import SwiftUI
import WaviKit

struct SimulatorView: View {
  let model: SimulatorPanelModel
  @Environment(\.simulators) private var simulators

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if case .devices = model.listing { SimulatorPicker(model: model) }
      if model.current?.inputBlocked == true { notice }
      switch model.listing {
      case .loading: Spacer(minLength: 0)
      case .noXcode: noXcode
      case .devices(let runtimes):
        if let device = model.device {
          screen(device)
        } else {
          SimulatorDeviceList(runtimes: runtimes, choose: model.choose)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onAppear { model.appeared(simulators) }
    .onDisappear { model.disappeared() }
    #if DEBUG
      .onChange(of: drawn, initial: true) { _, drawn in SimulatorPanelCheck.drawn = drawn }
    #endif
  }

  /// Device Hub row (Figma 76D): alert · text · 修复输入.
  private var notice: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.circle")
      Text("Device Hub 占用了点按和键盘")
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      Button("修复输入", action: model.repair)
        .controlSize(.small)
        .disabled(model.repairing)
    }
    .font(.callout)
    .frame(height: 28)
  }

  /// 需要 Xcode (Figma 76D): the title and its one action, centred.
  private var noXcode: some View {
    VStack(spacing: 8) {
      Text("需要 Xcode").font(.headline)
      Button("在 App Store 中打开", action: model.openXcodeInAppStore)
        .controlSize(.small)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func screen(_ device: SimDevice) -> some View {
    let current = model.current
    return ZStack {
      SimulatorScreenView(
        model: model, orientation: current?.orientation ?? .portrait, live: model.live, shows: model.shows,
        label: String(localized: "\(device.name) 屏幕"))
      if !model.live, let current {
        VStack(spacing: 8) {
          if current.phase == .failed {
            Text(verbatim: current.error ?? "")
              .multilineTextAlignment(.center)
            Button("重新连接", action: model.reconnect)
              .controlSize(.small)
          } else if current.phase == .booting {
            Text("正在启动")
          }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(32)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  #if DEBUG
    private var drawn: SimulatorPanelCheck.Drawn {
      let state: String
      var placeholder: [String] = []
      switch model.listing {
      case .loading: state = "loading"
      case .noXcode:
        state = "noXcode"
        placeholder = ["需要 Xcode", "在 App Store 中打开"]
      case .devices:
        state = model.device == nil ? "list" : "screen"
        if let current = model.current, !model.live, model.device != nil {
          if current.phase == .failed { placeholder = [current.error ?? "", "重新连接"] }
          if current.phase == .booting { placeholder = ["正在启动"] }
        }
      }
      return SimulatorPanelCheck.Drawn(
        state: state,
        picker: model.device.map { "\($0.name) · \($0.runtime)" } ?? (state == "noXcode" ? "" : "选择设备"),
        groups: model.runtimes.map { [$0.runtime] + $0.devices.map(\.name) },
        notice: model.current?.inputBlocked == true, placeholder: placeholder, live: model.live)
    }
  #endif
}

/// The device pop-up (Figma 138M Pop-Up Button): the chosen device · runtime, or 选择设备; its menu lists the devices
/// by runtime with the chosen one ticked. The list is read again when the pointer comes over it (Electron reads it when
/// the picker opens), so a device booted since shows its state.
private struct SimulatorPicker: View {
  let model: SimulatorPanelModel

  var body: some View {
    Menu {
      ForEach(model.runtimes, id: \.runtime) { group in
        Section(group.runtime) {
          ForEach(group.devices, id: \.udid) { device in
            Toggle(
              isOn: Binding(get: { device.udid == model.chosen }, set: { _ in model.choose(device.udid) })
            ) {
              Text(verbatim: device.name)
            }
          }
        }
      }
    } label: {
      if let device = model.device {
        Text(verbatim: "\(device.name) · \(device.runtime)")
      } else {
        Text("选择设备")
      }
    }
    .menuStyle(.button)
    .frame(maxWidth: .infinity)
    .disabled(model.runtimes.isEmpty)
    .onHover { if $0 { model.refresh() } }
  }
}

/// 选择设备 (Figma 76D): the simulators grouped by runtime, 28-high rows, 启动 (打开 for a booted one) on hover.
private struct SimulatorDeviceList: View {
  let runtimes: [SimRuntimeGroup]
  let choose: (String) -> Void

  var body: some View {
    if runtimes.isEmpty {
      Text("没有可用的 iOS 模拟器")
        .font(.callout)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(runtimes, id: \.runtime) { group in
            Text(verbatim: group.runtime)
              .font(.caption.monospaced())
              .foregroundStyle(.tertiary)
              .frame(height: 28)
              .padding(.horizontal, 8)
              .accessibilityAddTraits(.isHeader)
            ForEach(group.devices, id: \.udid) { device in
              SimulatorDeviceRow(device: device) { choose(device.udid) }
            }
          }
        }
      }
      .scrollIndicators(.automatic)
    }
  }
}

private struct SimulatorDeviceRow: View {
  let device: SimDevice
  let choose: () -> Void
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "iphone")
        .foregroundStyle(.secondary)
      Text(verbatim: device.name)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      Button(device.state == .booted ? LocalizedStringKey("打开") : "启动", action: choose)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .opacity(hovered ? 1 : 0)
    }
    .padding(.leading, 8)
    .padding(.trailing, 4)
    .frame(height: 28)
    .background(hovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
    .contentShape(.rect)
    .onHover { hovered = $0 }
    .onTapGesture(perform: choose)
  }
}

/// 主屏幕 and 旋转 in the pane header, while a device is chosen; they act once its frames come.
struct SimulatorPaneActions: View {
  let model: SimulatorPanelModel

  var body: some View {
    if model.device != nil {
      PaneAction(title: "主屏幕", symbol: "circle", action: model.home)
        .disabled(!model.live)
      PaneAction(title: "旋转", symbol: "arrow.clockwise", action: model.rotate)
        .disabled(!model.live)
    }
  }
}
