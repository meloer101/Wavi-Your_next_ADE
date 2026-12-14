// The streamer of one simulator as its device session sees it (PRD F17 · iOS 模拟器): its frames as an AsyncStream and
// its input, as serve-sim's `/ws` takes it ([tag][JSON], the tags in WaviKit's HidTag). In the app the streamer is
// serve-sim's capture and HID compiled into the process (mac/Packages/ServeSim, wrapped by WaviMac's
// ServeSimHelper.swift); tests give fakes.
import Foundation
import WaviKit

/// A running streamer of one device.
public protocol SimHelperHandle: AnyObject, Sendable {
  /// A new reader of the device's frames.
  func openStream() -> any SimFrameSource
  /// A new input channel to the device.
  func openSocket() -> any SimInputChannel
  /// Returns when the streamer has ended on its own (the simulator shut down) or was stopped.
  func waitExit() async
  /// Stops capture and input; returns once they are stopped.
  func stop() async
}

public enum SimStreamEvent: Sendable, Equatable {
  case frame(Data)
  /// The stream ended or failed on its own (never after stop()); the reason when it failed.
  case end(String?)
}

/// A frame stream as the device session sees it (tests give fakes).
public protocol SimFrameSource: AnyObject, Sendable {
  /// Frames, then at most one `.end`. Finishes after the end or a stop. A slow reader gets the newest few.
  var events: AsyncStream<SimStreamEvent> { get }
  func stop()
}

public enum SimSocketEvent: Sendable, Equatable {
  case config(SimScreenConfig)
  /// The channel closed on its own (never after close()).
  case closed
}

/// An input channel as the device session sees it (tests give fakes).
public protocol SimInputChannel: AnyObject, Sendable {
  var events: AsyncStream<SimSocketEvent> { get }
  /// Input after the channel closed is dropped (a stale tap is worse).
  func send(_ tag: UInt8, _ payload: OrderedJSON)
  func close()
}
