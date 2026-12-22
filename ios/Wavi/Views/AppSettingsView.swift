// 设置, the third tab (PRD F22 v1.372, Figma F1 `2650:2421`, F2 `2650:2551`, F3 `2650:2618`): the Mac and its link, then
// 这台手机 (notifications and the Live Activity, appearance, the app's icon, my picture, the start tab), storage and about. Not the
// per-session settings (the composer's setting menus). Mac 上的 Wavi is the Mac's own settings (MacPanesView.swift): 智能体,
// 指令, 额度, 自动化 and Worktree.
import PhotosUI
import SwiftUI
import UIKit

/// 外观 · 主题: stored as its raw value (`appearance.theme`); 跟随系统 hands the choice back to iOS.
enum AppTheme: String, CaseIterable, Identifiable {
  case system, light, dark

  var id: String { rawValue }

  /// What `.preferredColorScheme` takes: nil follows the system.
  var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }

  var label: String {
    switch self {
    case .system: String(localized: "跟随系统")
    case .light: String(localized: "浅色")
    case .dark: String(localized: "深色")
    }
  }
}

/// 会话 · 启动时打开: the tab the app opens on (`start.tab`).
enum StartTab: String, CaseIterable, Identifiable {
  case sessions, board

  var id: String { rawValue }

  var tab: RootTab { self == .board ? .board : .sessions }

  var label: String { self == .board ? String(localized: "看板") : String(localized: "会话") }

  /// The stored choice; a value this version does not know (or none) opens 会话.
  static func stored(_ raw: String?) -> StartTab { raw.flatMap(StartTab.init(rawValue:)) ?? .sessions }

  static var current: StartTab { stored(UserDefaults.standard.string(forKey: "start.tab")) }
}

/// The cache's size as the row shows it: `12 MB`.
func cacheSizeText(_ bytes: Int64) -> String {
  let formatter = ByteCountFormatter()
  formatter.countStyle = .file
  formatter.allowedUnits = [.useKB, .useMB, .useGB]
  formatter.allowsNonnumericFormatting = false
  return formatter.string(fromByteCount: bytes)
}

struct AppSettingsView: View {
  @Environment(AppModel.self) private var model
  @AppStorage("appearance.theme") private var theme: AppTheme = .system
  @AppStorage("start.tab") private var startTab: StartTab = .sessions
  @State private var appIcon = AppIconChoice.named(UIApplication.shared.alternateIconName)
  @State private var pickingAvatar = false
  @State private var avatarItem: PhotosPickerItem?
  @State private var avatarFailed = false
  @State private var clearing = false
  @State private var cacheBytes: Int64?

  var body: some View {
    Form {
      Section {
        NavigationLink { MacSettingsView() } label: {
          HStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(Color.textPrimary).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
              Text(model.macName).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
              LinkStatus(link: model.link, words: model.connection)
            }
          }
          .padding(.vertical, 2)
        }
      }
      Section("这台手机") {
        NavigationLink { NotificationSettingsView() } label: { SettingsLabel("通知与灵动岛", symbol: "bell.fill", color: .red) }
        Picker(selection: $theme) {
          ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
        } label: { SettingsLabel("外观", symbol: "paintbrush.fill", color: .blue) }
        .pickerStyle(.navigationLink)
        NavigationLink { AppIconSettingsView(choice: $appIcon) } label: {
          LabeledContent {
            Text(appIcon.label)
          } label: {
            Label { Text("App 图标") } icon: { AppIconThumb(choice: appIcon, side: 29) }
          }
        }
        Button {
          if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        } label: {
          HStack {
            SettingsLabel("语言", symbol: "globe", color: .blue).foregroundStyle(Color.textPrimary)
            Spacer()
            Image(systemName: "arrow.up.forward.square").foregroundStyle(Color.textHint)
          }
        }
        Picker(selection: $startTab) {
          ForEach(StartTab.allCases) { Text($0.label).tag($0) }
        } label: { SettingsLabel("启动时打开", symbol: "rectangle.portrait.on.rectangle.portrait", color: .indigo) }
        .pickerStyle(.navigationLink)
        Menu {
          Button(MyAvatar.shared.image == nil ? "选一张照片" : "更换") { pickingAvatar = true }
          if MyAvatar.shared.image != nil { Button("去掉", role: .destructive) { MyAvatar.shared.remove() } }
        } label: {
          HStack {
            SettingsLabel("头像", symbol: "person.crop.circle.fill", color: .gray).foregroundStyle(Color.textPrimary)
            Spacer()
            AvatarDisc(size: 28)
          }
        }
      }
      Section("Mac 上的 Wavi") {
        NavigationLink { AgentsSettingsView() } label: { SettingsLabel("智能体", symbol: "sparkles", color: .purple) }
        NavigationLink { InstructionsSettingsView() } label: { SettingsLabel("指令", symbol: "doc.text.fill", color: .gray) }
        NavigationLink { UsageSettingsView() } label: { SettingsLabel("额度", symbol: "chart.bar.fill", color: .green) }
        NavigationLink { AutomationSettingsView() } label: { SettingsLabel("自动化", symbol: "bolt.fill", color: .orange) }
        NavigationLink { WorktreeSettingsView() } label: { SettingsLabel("Worktree", symbol: "folder.fill", color: .blue) }
      }
      Section {
        Button { clearing = true } label: {
          LabeledContent { Text(cacheBytes.map(cacheSizeText) ?? "") } label: { SettingsLabel("清除本机缓存", symbol: "internaldrive.fill", color: .gray) }
        }
        .foregroundStyle(Color.textPrimary)
      }
      Section("关于") {
        LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
        LabeledContent("协议", value: "\(Shared.data.protocol)")
      }
    }
    .contentMargins(.top, 4, for: .scrollContent)
    .tabRootTitle("设置")
    .task { await loadSize() }
    .confirmationDialog("清除本机缓存", isPresented: $clearing, titleVisibility: .visible) {
      Button("清除", role: .destructive) {
        Task {
          await PhoneCache.shared.wipe()
          await loadSize()
        }
      }
    }
    .photosPicker(isPresented: $pickingAvatar, selection: $avatarItem, matching: .images)
    .onChange(of: avatarItem) { _, item in
      guard let item else { return }
      avatarItem = nil
      Task {
        let data = try? await item.loadTransferable(type: Data.self)
        if let data, await MyAvatar.shared.set(data) { return }
        avatarFailed = true
      }
    }
    .alert("这张照片没有设成头像", isPresented: $avatarFailed) { Button("好", role: .cancel) {} }
  }

  private func loadSize() async {
    cacheBytes = await Task.detached { PhoneCache.shared.size() }.value
  }
}

/// A settings row's label as iOS draws it: the symbol white on a small rounded square of its colour, then the words.
struct SettingsLabel: View {
  let title: LocalizedStringKey
  let symbol: String
  let color: Color

  init(_ title: LocalizedStringKey, symbol: String, color: Color) {
    self.title = title
    self.symbol = symbol
    self.color = color
  }

  var body: some View {
    Label {
      Text(title)
    } icon: {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
        .frame(width: 29, height: 29)
        .background(color, in: RoundedRectangle(cornerRadius: 7))
    }
  }
}

/// Mac 与连接 (F2 `2650:2551`): the Mac and its link, the addresses this phone tries (the one in use ticked, a failed one
/// with its reason), this phone's name, pairing another Mac, and 取消配对.
struct MacSettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var unpairing = false
  @State private var pairingAnother = false
  @State private var offer: PairingOffer?

  var body: some View {
    Form {
      Section {
        VStack(spacing: 8) {
          Image(systemName: "desktopcomputer").font(.system(size: 44)).foregroundStyle(Color.textPrimary)
          Text(model.macName).font(.ui(.title2)).foregroundStyle(Color.textPrimary).lineLimit(1)
          LinkStatus(link: model.link, words: model.connection)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
      }
      Section("地址") {
        ForEach(model.addresses, id: \.url) { address in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(address.url.replacing(/^wss?:\/\//, with: "")).font(.mono(.footnote)).foregroundStyle(Color.textPrimary)
              if let failure = address.failure { Text(failure).font(.ui(.footnote)).foregroundStyle(Color.textSecondary) }
            }
            Spacer()
            if model.link == .open(url: address.url) {
              Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
            }
          }
        }
      }
      Section("这台手机") {
        LabeledContent("名字", value: UIDevice.current.name)
      }
      Section("其他 Mac") {
        Button("配对另一台 Mac", systemImage: "qrcode.viewfinder") { pairingAnother = true }
      }
      Section {
        Button("取消配对", role: .destructive) { unpairing = true }
      }
    }
    .navigationTitle("Mac")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .sheet(isPresented: $pairingAnother) { PairView(offer: $offer, replacing: model.macName) }
    .confirmationDialog(model.macName, isPresented: $unpairing, titleVisibility: .visible) {
      Button("取消配对", role: .destructive) { model.forget() }
    }
  }
}

/// 通知与灵动岛 (F3 `2650:2618`): the switches this phone has today — the Live Activity and haptics. The push switches of
/// F3 come with the push relay.
struct NotificationSettingsView: View {
  @Environment(AppModel.self) private var model
  @AppStorage("activity.enabled") private var activityEnabled = true
  @AppStorage("haptics.enabled") private var haptics = true

  var body: some View {
    Form {
      Section("灵动岛和锁屏") {
        Toggle("实时活动", isOn: $activityEnabled)
      }
      Section("在 App 里") {
        Toggle("触感反馈", isOn: $haptics)
      }
    }
    .navigationTitle("通知与灵动岛")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .onChange(of: activityEnabled) { model.activitySwitchChanged() }
  }
}

/// A dot and the words for the link: the dot's colour follows the link, the words say it too.
struct LinkStatus: View {
  let link: LinkState
  let words: ConnectionWords

  var body: some View {
    let dot: Color = switch linkDot(link) {
    case .done: .statusDone
    case .warning: .noticeWarning
    case .error: .statusError
    }
    HStack(spacing: 6) {
      Circle().fill(dot).frame(width: 7, height: 7)
      Text(connectionStatusText(link, words: words)).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1)
    }
    .accessibilityElement(children: .combine)
  }
}

/// My picture, or the person mark on the subtle fill when none is set.
struct AvatarDisc: View {
  let size: CGFloat

  var body: some View {
    Group {
      if let image = MyAvatar.shared.image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Color.fillStrong.overlay { Image(systemName: "person.fill").font(.system(size: size * 0.5)).foregroundStyle(Color.textSecondary) }
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
  }
}
