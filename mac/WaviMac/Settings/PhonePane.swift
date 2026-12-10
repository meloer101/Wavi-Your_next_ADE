// 设置 · 手机 (PRD F22, Figma 139F 2366:21469 / 2374:33655; src/renderer/settings/PhonePane.tsx, phone-model.ts):
// 允许手机连接, what keeps the server from listening, the pairing QR and code with the address and network the phone
// reaches, and the paired phones with 撤销. While the pane shows, a code is kept current (a fresh one when it runs out);
// leaving the pane drops it (RemoteService `closePairing`). The QR is CoreImage's CIQRCodeGenerator.
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import WaviCore
import WaviKit

struct PhonePane: View {
  @Environment(Automation.self) private var automation

  var body: some View {
    let status = automation.remote
    let pairing = status?.listening == true ? status?.pairing : nil
    SettingsPane(title: "手机") {
      VStack(alignment: .leading, spacing: 10) {
        VStack(spacing: 0) {
          SettingsRow(label: "允许手机连接") {
            Toggle("允许手机连接", isOn: automation.toggle(\.remote.enabled, "remote", "enabled"))
              .toggleStyle(.switch)
              .controlSize(.small)
              .accessibilityIdentifier("phone.allow")
          }
        }
        .padding(.vertical, 4)
        .background(.fill.quinary, in: .rect(cornerRadius: 12))
        if automation.settings.remote.enabled, let status, !status.listening, let error = status.error {
          problem(error.contains("EADDRINUSE") ? "端口 \(status.port) 已被占用" : "没能开始监听")
        }
        if let status, status.listening, status.pairingLocked {
          problem("配对码输错太多次，已作废") {
            Button("换一个") { Task { await automation.newCode() } }
          }
        }
      }
      if let pairing, let status {
        SettingsGroup(title: "配对") {
          PairingBlock(pairing: pairing, status: status)
        }
      }
      if let status, !status.devices.isEmpty {
        SettingsGroup(title: "已配对的设备") {
          TimelineView(.periodic(from: .now, by: 30)) { context in
            ForEach(status.devices, id: \.id) { device in
              DeviceRow(device: device, now: context.date.timeIntervalSince1970 * 1000)
            }
          }
        }
      }
    }
    .task { await automation.phoneAppeared() }
    .onDisappear { Task { await automation.phoneGone() } }
    .task(id: pairing?.expiresAt) {
      // The code ran out while the pane was open: show a fresh one.
      guard let expiresAt = pairing?.expiresAt else { return }
      let left = expiresAt - WallClock.milliseconds()
      if left > 0 { try? await Task.sleep(for: .milliseconds(Int(left) + 50)) }
      guard !Task.isCancelled else { return }
      await automation.newCode()
    }
  }

  /// A line under the switch: the mark and its words (never colour alone), and an action.
  private func problem(_ text: LocalizedStringKey, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View
  {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
      Text(text).frame(maxWidth: .infinity, alignment: .leading)
      action()
    }
    .font(.system(size: 13))
    .padding(.horizontal, 14)
    .accessibilityElement(children: .combine)
  }
}

/// The QR on a white tile and what the phone needs: 配对码, 地址, 网络.
private struct PairingBlock: View {
  let pairing: RemotePairing
  let status: RemoteStatus

  var body: some View {
    HStack(alignment: .center, spacing: 20) {
      QRTile(link: pairing.link)
      VStack(alignment: .leading, spacing: 8) {
        field("配对码") {
          Text(verbatim: Remote.formatPairingCode(pairing.code))
            .font(.system(size: 13, design: .monospaced))
            .accessibilityIdentifier("phone.code")
        }
        if status.addresses.isEmpty {
          field("地址") { Text("没有可用的网络地址").foregroundStyle(.secondary) }
        } else {
          field("地址") {
            VStack(alignment: .leading, spacing: 4) {
              ForEach(status.addresses, id: \.url) { address in
                Text(verbatim: "\(address.host):\(status.port)")
                  .font(.system(size: 13, design: .monospaced))
                  .textSelection(.enabled)
              }
            }
          }
          field("网络") {
            VStack(alignment: .leading, spacing: 4) {
              ForEach(status.addresses, id: \.url) { address in
                address.kind == .tailscale ? Text("Tailscale · 已发布") : Text("局域网 · 同一个 Wi-Fi")
              }
            }
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private func field(_ label: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label)
        .foregroundStyle(.secondary)
        .frame(width: 56, alignment: .leading)
      value()
    }
    .font(.system(size: 13))
  }
}

/// 132 × 132 white, radius 8, the code 116 inside, drawn module by module.
private struct QRTile: View {
  let link: String

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8).fill(.white)
      if let image = Self.image(link) {
        Image(decorative: image, scale: 1)
          .interpolation(.none)
          .resizable()
          .frame(width: 116, height: 116)
      }
    }
    .frame(width: 132, height: 132)
    .accessibilityLabel(Text("配对二维码"))
    #if DEBUG
      .onAppear { AutomationProbe.qrShown = Self.image(link) != nil }
      .onDisappear { AutomationProbe.qrShown = false }
    #endif
  }

  /// The code's modules, one pixel each, no quiet zone (the tile is the margin).
  static func image(_ text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    // CoreImage adds a one-module margin on each side.
    let trimmed = output.cropped(to: output.extent.insetBy(dx: 1, dy: 1))
    return CIContext().createCGImage(trimmed, from: trimmed.extent)
  }
}

private struct DeviceRow: View {
  @Environment(Automation.self) private var automation
  let device: RemoteDeviceRow
  let now: Double

  var body: some View {
    HStack(spacing: 12) {
      Text(verbatim: device.name)
        .frame(maxWidth: .infinity, alignment: .leading)
      if device.online {
        Text("在线").foregroundStyle(.secondary)
      } else if let seen = device.lastSeenAt {
        Text(Self.lastSeen(seen, now: now)).foregroundStyle(.tertiary)
      }
      Button(
        String(
          localized: "撤销 · 设备", defaultValue: "撤销", comment: "Settings · Phone (Figma 139F): revoke a paired device")
      ) {
        Task { await automation.revoke(device.id) }
      }
      .controlSize(.small)
      .accessibilityIdentifier("phone.revoke.\(device.id)")
    }
    .font(.system(size: 13))
    .padding(.horizontal, 14)
    .frame(height: 36)
  }

  /// `刚刚`, `5 分钟前`, `3 小时前`, `3 天前` (phone-model.ts `lastSeenText`).
  static func lastSeen(_ at: Double, now: Double) -> LocalizedStringKey {
    let minutes = Int(((now - at) / 60_000).rounded(.down))
    if minutes < 1 { return "刚刚" }
    if minutes < 60 { return "\(minutes) 分钟前" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours) 小时前" }
    return "\(hours / 24) 天前"
  }
}
