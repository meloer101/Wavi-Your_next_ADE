// The right panel's iOS 模拟器 view (PRD F17 · Figma 76C / 76D), the port of src/shared/simulator.ts's pure parts and of
// the value checks of src/main/simulator/validate.ts (PRD §6.21): simctl parsing, the shown screen's state, input
// values and the orientation geometry. The MJPEG parser and serve-sim's wire format are in SimulatorWire.swift.
// Tests/WaviKitTests/Vectors/simulator.json replays the TS (src/shared/simulator.vectors.test.ts).
//
// The orientation geometry below (displayGeometry, rawPoint, rawDelta, rawBottomEdge, rotateRight, homeIndicatorBand)
// is adapted from serve-sim's src/client/simulator/orientation.ts, Copyright Evan Bacon, Apache-2.0
// (THIRD_PARTY_NOTICES.md).
import Foundation

// MARK: - Devices

public enum SimDeviceState: String, Sendable, Equatable {
  case booted, booting, shutdown, other
}

public struct SimDevice: Sendable, Equatable {
  public var udid: String
  public var name: String
  public var state: SimDeviceState
  /// Display name of its runtime, e.g. "iOS 26.3".
  public var runtime: String

  public init(udid: String, name: String, state: SimDeviceState, runtime: String) {
    self.udid = udid
    self.name = name
    self.state = state
    self.runtime = runtime
  }
}

public struct SimRuntimeGroup: Sendable, Equatable {
  /// "iOS 26.3"
  public var runtime: String
  public var devices: [SimDevice]

  public init(runtime: String, devices: [SimDevice]) {
    self.runtime = runtime
    self.devices = devices
  }
}

/// What 选择设备 lists: no Xcode (xcrun simctl failed), or the available iOS simulators grouped by runtime.
public enum SimulatorListing: Sendable, Equatable {
  case noXcode
  case devices(runtimes: [SimRuntimeGroup], lastUdid: String?)
}

public enum Simulator {
  /// `/^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/i`.
  public static func isUdid(_ value: String) -> Bool {
    let units = Array(value.utf16)
    guard units.count == 36 else { return false }
    for (i, unit) in units.enumerated() {
      if [8, 13, 18, 23].contains(i) {
        if unit != 0x2D { return false }
      } else if !isHex(unit) {
        return false
      }
    }
    return true
  }

  static func isHex(_ unit: UInt16) -> Bool {
    (0x30...0x39).contains(unit) || (0x41...0x46).contains(unit) || (0x61...0x66).contains(unit)
  }

  /// `/SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?$/`: the version's digit runs of the leftmost match.
  static func iosRuntimeParts(_ key: String) -> [String]? {
    let units = Array(key.utf16)
    let marker = Array("SimRuntime.iOS-".utf16)
    var start = 0
    while start + marker.count <= units.count {
      if Array(units[start..<start + marker.count]) == marker,
        let parts = versionParts(units[(start + marker.count)...])
      {
        return parts
      }
      start += 1
    }
    return nil
  }

  /// `^(\d+)-(\d+)(?:-(\d+))?$` on the rest of the key (ASCII digits).
  private static func versionParts(_ rest: ArraySlice<UInt16>) -> [String]? {
    let parts = rest.split(separator: 0x2D, omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    for part in parts where part.isEmpty || !part.allSatisfy({ (0x30...0x39).contains($0) }) { return nil }
    return parts.map { JSText.string($0) }
  }

  /// `com.apple.CoreSimulator.SimRuntime.iOS-26-3` → "iOS 26.3"; nil for any other platform.
  public static func iosRuntimeName(_ key: String) -> String? {
    guard let parts = iosRuntimeParts(key) else { return nil }
    return "iOS " + parts.joined(separator: ".")
  }

  private static func runtimeVersion(_ key: String) -> [Double] {
    guard let parts = iosRuntimeParts(key) else { return [] }
    return [Double(parts[0]) ?? 0, Double(parts[1]) ?? 0, parts.count > 2 ? Double(parts[2]) ?? 0 : 0]
  }

  /// `compareVersionsDesc`: a NaN difference (∞ − ∞) ends the comparison as equal, as a NaN comparator does in JS.
  private static func compareVersionsDesc(_ a: [Double], _ b: [Double]) -> Double {
    for i in 0..<max(a.count, b.count) {
      let d = (i < b.count ? b[i] : 0) - (i < a.count ? a[i] : 0)
      if d.isNaN { return 0 }
      if d != 0 { return d }
    }
    return 0
  }

  private static func deviceState(_ raw: OrderedJSON?) -> SimDeviceState {
    switch raw?.string {
    case "Booted": .booted
    case "Booting": .booting
    case "Shutdown": .shutdown
    default: .other
    }
  }

  /// `xcrun simctl list devices available -j` → its iOS simulators grouped by runtime, newest runtime first, devices in
  /// simctl's order. Malformed entries are skipped; anything that is not that JSON gives no groups.
  public static func parseSimctlDevices(_ json: OrderedJSON?) -> [SimRuntimeGroup] {
    guard let devices = json?["devices"]?.object else { return [] }
    var groups: [(key: String, index: Int, group: SimRuntimeGroup)] = []
    for (key, list) in devices.entries {
      guard let runtime = iosRuntimeName(key), let list = list.array else { continue }
      var group = SimRuntimeGroup(runtime: runtime, devices: [])
      for raw in list {
        guard let entry = raw.object, let udid = entry["udid"]?.string, isUdid(udid),
          let name = entry["name"]?.string, !name.isEmpty, entry["isAvailable"] != .bool(false)
        else { continue }
        group.devices.append(SimDevice(udid: udid, name: name, state: deviceState(entry["state"]), runtime: runtime))
      }
      if !group.devices.isEmpty { groups.append((key, groups.count, group)) }
    }
    // Array.prototype.sort is stable: equal versions keep simctl's order.
    groups.sort { a, b in
      let d = compareVersionsDesc(runtimeVersion(a.key), runtimeVersion(b.key))
      return d != 0 ? d < 0 : a.index < b.index
    }
    return groups.map(\.group)
  }

  public static func findDevice(_ runtimes: [SimRuntimeGroup], _ udid: String?) -> SimDevice? {
    guard let udid, !udid.isEmpty else { return nil }
    for group in runtimes {
      for device in group.devices where device.udid == udid { return device }
    }
    return nil
  }

  /// The device the view opens on: the remembered one while it is booted (or still booting), else the first booted
  /// one, else none (选择设备).
  public static func initialDevice(_ runtimes: [SimRuntimeGroup], lastUdid: String?) -> SimDevice? {
    if let last = findDevice(runtimes, lastUdid), last.state == .booted || last.state == .booting { return last }
    for group in runtimes {
      for device in group.devices where device.state == .booted { return device }
    }
    return nil
  }

  /// Xcode's page in the Mac App Store (在 App Store 中打开).
  public static let xcodeAppStoreURL = "macappstore://apps.apple.com/app/id497799835"
}

// MARK: - Screen state

public enum SimOrientation: String, Sendable, Equatable, CaseIterable {
  case portrait
  case portraitUpsideDown = "portrait_upside_down"
  case landscapeLeft = "landscape_left"
  case landscapeRight = "landscape_right"

  /// Rotation button (RotateCw): the device turns clockwise.
  public var rotatedRight: SimOrientation {
    switch self {
    case .portrait: .landscapeRight
    case .landscapeRight: .portraitUpsideDown
    case .portraitUpsideDown: .landscapeLeft
    case .landscapeLeft: .portrait
    }
  }

  var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }
}

/// booting: `simctl bootstatus -b` · connecting: helper starting, no frame yet · live: frames · failed: see `error`.
public enum SimulatorPhase: String, Sendable, Equatable {
  case booting, connecting, live, failed
}

public struct SimulatorScreen: Sendable, Equatable {
  public var udid: String
  public var phase: SimulatorPhase
  public var orientation: SimOrientation
  /// Xcode 27's Device Hub has the device's input: taps and keys do not reach it until 修复输入.
  public var inputBlocked: Bool
  public var error: String?

  public init(
    udid: String, phase: SimulatorPhase, orientation: SimOrientation, inputBlocked: Bool, error: String?
  ) {
    self.udid = udid
    self.phase = phase
    self.orientation = orientation
    self.inputBlocked = inputBlocked
    self.error = error
  }
}

/// The failures the view shows.
public enum SimulatorFailure: Sendable, Equatable {
  case missing, boot, helper, stopped
  /// No `node` 20 or later on the login shell's PATH to run serve-sim with.
  case node

  public func text(_ lang: Lang) -> String {
    switch self {
    case .missing: localized("找不到这台模拟器", lang)
    case .boot: localized("模拟器没能启动", lang)
    case .helper: localized("没能连接到模拟器", lang)
    case .stopped: localized("模拟器已关闭", lang)
    case .node: localized("需要 Node.js 20 或更新版本才能运行 iOS 模拟器", lang)
    }
  }
}

// MARK: - Input

public enum SimTouchPhase: String, Sendable, Equatable {
  case begin, move, end
}

public enum SimKeyPhase: String, Sendable, Equatable {
  case down, up
}

public enum SimEdge {
  public static let none = 0
  public static let left = 1
  public static let top = 2
  public static let bottom = 3
  public static let right = 4
}

/// A finite number in 0...1.
private func isUnit(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 1 }

/// Normalised to the device's raw screen, 0...1. `edge` 0 or one of the SimEdge values (system edge gesture).
public struct SimTouch: Sendable, Equatable {
  public var phase: SimTouchPhase
  public var x: Double
  public var y: Double
  public var edge: Int

  /// nil for values `parseTouch` refuses: a coordinate outside 0...1 or not finite, an unknown edge.
  public init?(phase: SimTouchPhase, x: Double, y: Double, edge: Int) {
    guard isUnit(x), isUnit(y), (SimEdge.none...SimEdge.right).contains(edge) else { return nil }
    self.phase = phase
    self.x = x
    self.y = y
    self.edge = edge
  }
}

/// A wheel / trackpad pan: deltas in fractions of the raw screen (positive dy = content scrolls down), anchor 0...1.
public struct SimScroll: Sendable, Equatable {
  /// One wheel event moves at most this many screens.
  public static let maxDelta = 4.0

  public var dx: Double
  public var dy: Double
  public var x: Double
  public var y: Double

  /// nil for values `parseScroll` refuses: a delta past ±maxDelta or not finite, an anchor outside 0...1.
  public init?(dx: Double, dy: Double, x: Double, y: Double) {
    guard dx.isFinite, abs(dx) <= Self.maxDelta, dy.isFinite, abs(dy) <= Self.maxDelta, isUnit(x), isUnit(y)
    else { return nil }
    self.dx = dx
    self.dy = dy
    self.x = x
    self.y = y
  }
}

public enum SimKey {
  /// Highest usage the key input accepts (the keyboard page's modifiers end at 0xe7).
  public static let maxUsage = 0xE7

  /// `parseUsage`: a USB HID keyboard usage, 1...0xe7.
  public static func isUsage(_ usage: Int) -> Bool { (1...maxUsage).contains(usage) }
}

// MARK: - Geometry (the view)

public struct SimSize: Sendable, Equatable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

public struct SimRect: Sendable, Equatable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

public struct SimDisplayGeometry: Sendable, Equatable {
  /// The screen as the user sees it (landscape when the device is turned).
  public var display: SimSize
  /// Clockwise degrees to turn the raw frame by to show it (0 when the helper already sends it turned).
  public var rotation: Double
  /// Taps map back to raw coordinates through this orientation; nil when the frame is not turned here.
  public var inputOrientation: SimOrientation?
}

extension Simulator {
  /// The screen's corner radius as a share of its shorter side (iPhone 17 Pro: 0.137).
  public static let cornerRatio = 0.137
  /// A drag that starts in the bottom 7% of the shown screen is the home indicator's swipe.
  public static let homeIndicatorBand = 0.93

  private static func rotation(for orientation: SimOrientation) -> Double {
    switch orientation {
    case .landscapeLeft: 90
    case .landscapeRight: -90
    case .portraitUpsideDown: 180
    case .portrait: 0
    }
  }

  /// How a frame of `width × height` is shown for `orientation`; nil before the first frame.
  public static func displayGeometry(width: Double, height: Double, orientation: SimOrientation)
    -> SimDisplayGeometry?
  {
    guard width > 0, height > 0 else { return nil }
    let landscape = orientation.isLandscape || width > height
    let display =
      landscape
      ? SimSize(width: max(width, height), height: min(width, height))
      : SimSize(width: min(width, height), height: max(width, height))
    let turn = rotation(for: orientation)
    let rawLandscape = width > height
    let needsRotation = turn == 180 || (abs(turn) == 90 && !rawLandscape)
    return SimDisplayGeometry(
      display: display, rotation: needsRotation ? turn : 0, inputOrientation: needsRotation ? orientation : nil)
  }

  /// `content` scaled to fit inside `box` and centred in it; empty when either has no area.
  public static func fitRect(_ box: SimRect, _ content: SimSize) -> SimRect {
    guard box.width > 0, box.height > 0, content.width > 0, content.height > 0 else {
      return SimRect(x: box.x, y: box.y, width: 0, height: 0)
    }
    let scale = min(box.width / content.width, box.height / content.height)
    let width = content.width * scale
    let height = content.height * scale
    return SimRect(
      x: box.x + (box.width - width) / 2, y: box.y + (box.height - height) / 2, width: width, height: height)
  }

  /// A point inside the shown screen as 0...1 of it; nil outside (unless `clamp`, for a drag that leaves the screen).
  public static func normalizedPoint(x px: Double, y py: Double, in screen: SimRect, clamp: Bool = false) -> (
    x: Double, y: Double
  )? {
    guard screen.width > 0, screen.height > 0 else { return nil }
    let x = (px - screen.x) / screen.width
    let y = (py - screen.y) / screen.height
    // Math.min / Math.max: a NaN stays NaN.
    if clamp { return (x.isNaN ? x : min(1, max(0, x)), y.isNaN ? y : min(1, max(0, y))) }
    return x >= 0 && x <= 1 && y >= 0 && y <= 1 ? (x, y) : nil
  }

  /// A shown-screen point in the raw frame's coordinates.
  public static func rawPoint(_ orientation: SimOrientation?, x: Double, y: Double) -> (x: Double, y: Double) {
    switch orientation {
    case .landscapeLeft: (y, 1 - x)
    case .landscapeRight: (1 - y, x)
    case .portraitUpsideDown: (1 - x, 1 - y)
    default: (x, y)
    }
  }

  /// A shown-screen delta (scroll) in the raw frame's coordinates.
  public static func rawDelta(_ orientation: SimOrientation?, dx: Double, dy: Double) -> (dx: Double, dy: Double) {
    switch orientation {
    case .landscapeLeft: (dy, -dx)
    case .landscapeRight: (-dy, dx)
    case .portraitUpsideDown: (-dx, -dy)
    default: (dx, dy)
    }
  }

  /// The shown screen's bottom edge as the raw device's edge.
  public static func rawBottomEdge(_ orientation: SimOrientation?) -> Int {
    switch orientation {
    case .landscapeLeft: SimEdge.right
    case .landscapeRight: SimEdge.left
    case .portraitUpsideDown: SimEdge.top
    default: SimEdge.bottom
    }
  }
}

// MARK: - Node for serve-sim

/// serve-sim runs on the user's Node.js (the native app bundles none); its package.json asks for Node 20 or later.
public enum SimNode {
  public static let minimumMajor = 20

  /// The major version in `node --version`'s output (`v20.11.1` → 20); nil for anything else.
  public static func majorVersion(_ output: String) -> Int? {
    let text = output.jsTrimmed
    guard text.hasPrefix("v") else { return nil }
    let digits = text.dropFirst().prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 6, text.dropFirst(1 + digits.count).first == "." else { return nil }
    return Int(digits)
  }
}
