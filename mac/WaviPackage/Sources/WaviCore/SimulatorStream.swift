// The helper's two connections (PRD F17 · iOS 模拟器), the port of src/main/simulator/stream.ts: its MJPEG stream,
// split into JPEG frames and handed out as an AsyncStream, and its input WebSocket, which takes [tag][JSON] frames and
// sends back the screen's size and orientation. The stream is read with Network.framework and parsed here (URLSession
// would split multipart/x-mixed-replace itself); the socket is a URLSessionWebSocketTask.
import Foundation
import Network
import WaviKit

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
  /// The socket closed on its own (never after close()).
  case closed
}

/// An input socket as the device session sees it (tests give fakes).
public protocol SimInputChannel: AnyObject, Sendable {
  var events: AsyncStream<SimSocketEvent> { get }
  /// Sent only while the socket is open: input before it opened or after it closed is dropped (a stale tap is worse).
  func send(_ tag: UInt8, _ payload: OrderedJSON)
  func close()
}

/// Reads `url` (multipart/x-mixed-replace over HTTP/1.1 on loopback) and yields each JPEG until stopped or the body
/// ends.
public final class FrameStream: SimFrameSource, @unchecked Sendable {
  public let events: AsyncStream<SimStreamEvent>
  private let continuation: AsyncStream<SimStreamEvent>.Continuation
  private let queue = DispatchQueue(label: "app.wavi.simulator-stream")
  private let lock = NSLock()
  private var connection: NWConnection?
  private var over = false
  private var reader = HttpBodyReader()
  private var parser = MjpegParser()

  public init(url: String) {
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4))
    guard let components = URLComponents(string: url), components.scheme?.lowercased() == "http",
      let host = components.host, let port = NWEndpoint.Port(rawValue: UInt16(clamping: components.port ?? 80))
    else {
      end("bad stream url")
      return
    }
    let path =
      (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath)
      + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
    let request = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nAccept: */*\r\nConnection: close\r\n\r\n"
    let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
    lock.lock()
    self.connection = connection
    lock.unlock()
    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        connection.send(
          content: Data(request.utf8),
          completion: .contentProcessed { [weak self] error in
            if let error { self?.end(error.localizedDescription) }
          })
        receive(connection)
      // A refused connection waits for the network to change: fetch fails at once.
      case .waiting(let error), .failed(let error): end(error.localizedDescription)
      default: break
      }
    }
    connection.start(queue: queue)
  }

  deinit { connection?.cancel() }

  public func stop() {
    lock.lock()
    let connection = over ? nil : self.connection
    over = true
    lock.unlock()
    connection?.cancel()
    continuation.finish()
  }

  private func receive(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        let body: [UInt8]
        do {
          body = try reader.push(Array(data))
        } catch let failure as HttpBodyReader.Failure {
          return end(Self.describe(failure))
        } catch {
          return end("\(error)")
        }
        if !body.isEmpty {
          for frame in parser.push(body) { yield(.frame(Data(frame))) }
        }
      }
      if let error { return end(error.localizedDescription) }
      if complete { return end(nil) }
      receive(connection)
    }
  }

  private static func describe(_ failure: HttpBodyReader.Failure) -> String {
    switch failure {
    case .status(let code): "stream answered \(code)"
    case .malformed: "stream is not HTTP"
    }
  }

  private func yield(_ event: SimStreamEvent) {
    lock.lock()
    let live = !over
    lock.unlock()
    if live { continuation.yield(event) }
  }

  private func end(_ reason: String?) {
    lock.lock()
    let first = !over
    over = true
    let connection = self.connection
    lock.unlock()
    guard first else { return }
    connection?.cancel()
    continuation.yield(.end(reason))
    continuation.finish()
  }
}

/// The helper's input socket. Input sent before it opens, or after it closed, is dropped.
public final class InputSocket: NSObject, SimInputChannel, URLSessionWebSocketDelegate, @unchecked Sendable {
  public let events: AsyncStream<SimSocketEvent>
  private let continuation: AsyncStream<SimSocketEvent>.Continuation
  private let lock = NSLock()
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?
  private var isOpen = false
  private var over = false

  public init(url: String) {
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    super.init()
    guard let url = URL(string: url) else {
      closedOnItsOwn()
      return
    }
    let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    let task = session.webSocketTask(with: url)
    lock.lock()
    self.session = session
    self.task = task
    lock.unlock()
    task.resume()
  }

  public var open: Bool {
    lock.lock()
    defer { lock.unlock() }
    return isOpen
  }

  public func send(_ tag: UInt8, _ payload: OrderedJSON) {
    lock.lock()
    let task = isOpen ? self.task : nil
    lock.unlock()
    task?.send(.data(Data(SimWire.encodeHid(tag, payload)))) { _ in }
  }

  public func close() {
    lock.lock()
    let first = !over
    over = true
    isOpen = false
    let (task, session) = (self.task, self.session)
    lock.unlock()
    guard first else { return }
    continuation.finish()
    task?.cancel(with: .normalClosure, reason: nil)
    session?.finishTasksAndInvalidate()
  }

  public func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
  ) {
    lock.lock()
    isOpen = !over
    lock.unlock()
    receive(webSocketTask)
  }

  public func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
    reason: Data?
  ) {
    closedOnItsOwn()
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    closedOnItsOwn()
  }

  private func receive(_ task: URLSessionWebSocketTask) {
    task.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(.data(let data)):
        if let config = SimWire.parseConfigMessage(Array(data)) { yield(.config(config)) }
        receive(task)
      case .success:
        // Text messages carry nothing for the app.
        receive(task)
      case .failure:
        closedOnItsOwn()
      }
    }
  }

  private func yield(_ event: SimSocketEvent) {
    lock.lock()
    let live = !over
    lock.unlock()
    if live { continuation.yield(event) }
  }

  private func closedOnItsOwn() {
    lock.lock()
    let first = !over
    over = true
    isOpen = false
    let session = self.session
    lock.unlock()
    guard first else { return }
    continuation.yield(.closed)
    continuation.finish()
    session?.invalidateAndCancel()
  }
}
