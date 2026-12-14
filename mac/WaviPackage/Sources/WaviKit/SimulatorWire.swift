// serve-sim's input format (PRD F17 · iOS 模拟器), the pure parts of src/main/simulator/stream.ts: the [tag][JSON] input
// its /ws takes (src/device-session.ts handleHidMessage), which the app's in-process streamer reads in the same shape.
// Replayed by Tests/WaviKitTests/SimulatorTests.swift.
import Foundation

/// Input tags of serve-sim's /ws protocol (src/device-session.ts handleHidMessage).
public enum HidTag {
  public static let touch: UInt8 = 0x03
  public static let button: UInt8 = 0x04
  public static let key: UInt8 = 0x06
  public static let orientation: UInt8 = 0x07
  public static let scroll: UInt8 = 0x0B
}

/// The screen's orientation as the streamer reports it (serve-sim's /ws config message).
public struct SimScreenConfig: Sendable, Equatable {
  public var orientation: SimOrientation

  public init(orientation: SimOrientation) { self.orientation = orientation }
}

public enum SimWire {
  /// A touch's payload: `{ type, x, y }`, plus `edge` when it is not 0.
  public static func touchPayload(_ touch: SimTouch) -> OrderedJSON {
    .fields([
      ("type", .string(touch.phase.rawValue)), ("x", .number(touch.x)), ("y", .number(touch.y)),
      ("edge", touch.edge != 0 ? .number(Double(touch.edge)) : nil),
    ])
  }

  public static func scrollPayload(_ scroll: SimScroll) -> OrderedJSON {
    .fields([
      ("dx", .number(scroll.dx)), ("dy", .number(scroll.dy)), ("x", .number(scroll.x)), ("y", .number(scroll.y)),
    ])
  }

  public static func keyPayload(_ phase: SimKeyPhase, usage: Int) -> OrderedJSON {
    .fields([("type", .string(phase.rawValue)), ("usage", .number(Double(usage)))])
  }

  public static let homePayload = OrderedJSON.fields([("button", .string("home"))])

  public static func orientationPayload(_ orientation: SimOrientation) -> OrderedJSON {
    .fields([("orientation", .string(orientation.rawValue))])
  }
}
