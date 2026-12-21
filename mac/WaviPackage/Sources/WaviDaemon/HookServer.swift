// The hook socket's HTTP server, ported from src/main/hooks/server.ts (Node's http server on a Unix socket):
// resources/hooks/tr-hook.sh POSTs each hook payload with curl and prints the response body, which is how a
// PermissionRequest decision reaches the agent. Authenticated with the token in `X-TR-Token`; the socket's directory is
// 0700 and the socket 0600. One request per connection: the response closes it.
import Darwin
import Foundation
import WaviKit

/// PostToolUse carries whole tool outputs; anything beyond this is dropped (the hook sees a 413).
let hookMaxBodyBytes = 32 * 1024 * 1024
/// Node's default limit on a request's head (`--max-http-header-size`).
private let maxHeadBytes = 16 * 1024
/// Node's `server.headersTimeout` default: the whole head must arrive within this.
let hookHeadersTimeoutMs = 60_000
/// Node's `server.requestTimeout` default: the whole request (head and body) must arrive within this.
let hookRequestTimeoutMs = 300_000
/// Open connections beyond this are closed as they come (Node sets no limit; a peer that opens connections and sends
/// nothing must not take every descriptor the PTYs need).
let hookMaxConnections = 128
/// The agents launched with Wavi's hooks (`HOOK_AGENTS` in src/shared/agents.ts).
let hookAgents: Set<String> = ["claude", "codex", "gemini", "qwen", "pi"]
let hookSocketName = "hook.sock"

struct HookRequest {
  var event: String
  var sessionId: String
  var agent: String
  /// The parsed body; nil when it was not valid JSON (`undefined` in the TS server).
  var payload: OrderedJSON?
}

enum HookResponse {
  case body(String)
  /// The handler does not know the session: 404, and the hook script prints nothing.
  case unknownSession
}

@MainActor
final class HookServer {
  typealias Handler = (HookRequest, @escaping (HookResponse) -> Void) -> Void

  let socketPath: String
  private let token: Data
  private let handler: Handler
  private var fd: Int32 = -1
  private var source: DispatchSourceRead?
  private var identity: (dev: dev_t, ino: ino_t)?
  private var connections: [ObjectIdentifier: HookConnection] = [:]
  /// The connections it holds now (the tests wait for their clients to be accepted).
  var openConnections: Int { connections.count }
  fileprivate let headersTimeoutMs: Int
  fileprivate let requestTimeoutMs: Int
  private let maxConnections: Int

  /// Creates `socketDir` (0700) and listens on `hook.sock` in it, replacing a socket file a crashed run left. Throws
  /// when the directory is not ours: a symlink, another user's (a /tmp fallback someone else made first), or one whose
  /// mode cannot be set, as the TS server's `chmodSync` throws.
  init(
    socketDir: String, token: String, headersTimeoutMs: Int = hookHeadersTimeoutMs,
    requestTimeoutMs: Int = hookRequestTimeoutMs, maxConnections: Int = hookMaxConnections,
    handler: @escaping Handler
  ) throws {
    try FileManager.default.createDirectory(
      atPath: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(socketDir, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { throw POSIXError(.EPERM) }
    guard chmod(socketDir, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
    socketPath = (socketDir as NSString).appendingPathComponent(hookSocketName)
    self.token = Data(token.utf8)
    self.handler = handler
    self.headersTimeoutMs = headersTimeoutMs
    self.requestTimeoutMs = requestTimeoutMs
    self.maxConnections = maxConnections
    unlink(socketPath)
    fd = try listenUnix(socketPath)
    guard chmod(socketPath, 0o600) == 0 else {
      let code = errno
      Darwin.close(fd)
      unlink(socketPath)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EPERM)
    }
    identity = fileIdentity(socketPath)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    let fd = fd
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    self.source = source
  }

  /// Takes over a listening hook socket inherited across an in-place upgrade: it does not create the directory or
  /// replace the socket file, and keeps the file identity so a later shutdown removes only its own socket.
  init(
    token: String, adopting fd: Int32, socketPath: String, identity: (dev: dev_t, ino: ino_t)?,
    headersTimeoutMs: Int = hookHeadersTimeoutMs, requestTimeoutMs: Int = hookRequestTimeoutMs,
    maxConnections: Int = hookMaxConnections, handler: @escaping Handler
  ) {
    self.socketPath = socketPath
    self.token = Data(token.utf8)
    self.handler = handler
    self.headersTimeoutMs = headersTimeoutMs
    self.requestTimeoutMs = requestTimeoutMs
    self.maxConnections = maxConnections
    self.fd = fd
    self.identity = identity
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    self.source = source
  }

  /// The listening descriptor, for the next daemon process to inherit across an in-place upgrade.
  var listeningDescriptor: Int32 { fd }
  var socketIdentity: (dev: dev_t, ino: ino_t)? { identity }

  /// Stops listening, drops open requests and removes the socket (the directory stays: the daemon owns it).
  func close() {
    source?.cancel()
    source = nil
    for connection in Array(connections.values) { connection.connection.destroy() }
    connections.removeAll()
    unlinkIfSame(socketPath, identity)
  }

  private func acceptAll() {
    while true {
      let client = accept(fd, nil, nil)
      if client < 0 { return }
      guard connections.count < maxConnections else {
        Darwin.close(client)
        continue
      }
      let connection = HookConnection(fd: client, server: self)
      let key = ObjectIdentifier(connection)
      connections[key] = connection
      connection.connection.onClose = { [weak self, weak connection] in
        connection?.cancelTimers()
        self?.connections[key] = nil
      }
      connection.connection.start()
    }
  }

  fileprivate func tokenMatches(_ given: String?) -> Bool {
    guard let given else { return false }
    let candidate = Data(given.utf8)
    guard candidate.count == token.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(candidate, token) { difference |= a ^ b }
    return difference == 0
  }

  fileprivate func dispatch(_ request: HookRequest, _ respond: @escaping (HookResponse) -> Void) {
    handler(request, respond)
  }
}

/// One HTTP/1.1 request on an accepted connection: the head, then a Content-Length or chunked body.
@MainActor
private final class HookConnection {
  let connection: Connection
  private unowned let server: HookServer
  private var head = Data()
  private var body = Data()
  private var request: HookRequest?
  private var bodyLeft: Int?
  private var chunked: ChunkedBody?
  /// The request went to the handler: later bytes from the client are ignored.
  private var dispatched = false
  private var done = false
  private var headersTimer: DispatchSourceTimer?
  private var requestTimer: DispatchSourceTimer?

  init(fd: Int32, server: HookServer) {
    connection = Connection(fd: fd)
    self.server = server
    connection.onBytes = { [unowned self] bytes in receive(bytes) }
    // Node answers a request too slow to arrive with 408 and closes the connection.
    headersTimer = after(server.headersTimeoutMs) { [weak self] in self?.respond(408) }
    requestTimer = after(server.requestTimeoutMs) { [weak self] in self?.respond(408) }
  }

  fileprivate func cancelTimers() {
    headersTimer?.cancel()
    headersTimer = nil
    requestTimer?.cancel()
    requestTimer = nil
  }

  private func receive(_ bytes: UnsafeRawBufferPointer) {
    guard !done, !dispatched else { return }
    if request == nil {
      head.append(contentsOf: bytes)
      guard let end = head.firstRange(of: Data("\r\n\r\n".utf8)) else {
        if head.count > maxHeadBytes { respond(431) }
        return
      }
      let rest = head[end.upperBound...]
      guard let text = String(data: head[..<end.lowerBound], encoding: .utf8) else { return respond(400) }
      guard readHead(text) else { return }
      headersTimer?.cancel()
      headersTimer = nil
      head = Data()
      take(rest)
    } else {
      take(Data(bytes))
    }
  }

  /// The request line and headers; false when it answered already.
  private func readHead(_ text: String) -> Bool {
    let lines = text.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else {
      respond(400)
      return false
    }
    var headers: [String: String] = [:]
    var lengths: [String] = []
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      if name == "content-length" { lengths.append(value) }
      // Node joins repeated headers it does not know with ", ".
      headers[name] = headers[name].map { "\($0), \(value)" } ?? value
    }
    // As Node's parser: a length that is no decimal number, two that differ, or one next to chunked is a bad request.
    let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
    var length = 0
    if let first = lengths.first {
      guard first.wholeMatch(of: /[0-9]+/) != nil, let value = Int(first), lengths.allSatisfy({ $0 == first }),
        !isChunked
      else {
        respond(400)
        return false
      }
      length = value
    }
    // Node answers `Expect: 100-continue` before the handler sees the request (curl asks for bodies over 1 MB).
    if headers["expect"]?.lowercased() == "100-continue" {
      connection.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
    }
    let target = String(parts[1])
    let path = String(target.prefix { $0 != "?" && $0 != "#" })
    let query = queryItems(target)
    let event = path.wholeMatch(of: /\/hook\/([A-Za-z]+)/).map { String($0.1) }
    let sessionId = query["session"] ?? ""
    let agent = query["agent"] ?? "claude"
    guard parts[0] == "POST", server.tokenMatches(headers["x-tr-token"]) else {
      respond(403)
      return false
    }
    guard let event, event.wholeMatch(of: /[A-Za-z]{1,40}/) != nil,
      sessionId.wholeMatch(of: /[A-Za-z0-9._:-]{1,128}/) != nil, hookAgents.contains(agent)
    else {
      respond(400)
      return false
    }
    request = HookRequest(event: event, sessionId: sessionId, agent: agent, payload: nil)
    if isChunked {
      chunked = ChunkedBody()
    } else {
      guard length <= hookMaxBodyBytes else {
        respond(413)
        return false
      }
      bodyLeft = length
    }
    return true
  }

  private func take(_ bytes: Data) {
    if var chunked {
      switch chunked.push(bytes, into: &body, limit: hookMaxBodyBytes) {
      case .more: self.chunked = chunked
      case .done: finish()
      case .invalid: respond(400)
      case .tooLarge: respond(413)
      }
      return
    }
    guard let left = bodyLeft else { return }
    if left > 0 {
      let part = bytes.prefix(left)
      body.append(part)
      bodyLeft = left - part.count
    }
    if bodyLeft == 0 { finish() }
  }

  private func finish() {
    guard var request, !done else { return }
    dispatched = true
    cancelTimers()
    request.payload = OrderedJSON.parse(String(decoding: body, as: UTF8.self))
    body = Data()
    bodyLeft = nil
    chunked = nil
    self.request = nil
    server.dispatch(request) { [weak self] response in
      switch response {
      case .body(let text): self?.respond(200, text)
      case .unknownSession: self?.respond(404)
      }
    }
  }

  private func respond(_ status: Int, _ body: String = "") {
    guard !done else { return }
    done = true
    cancelTimers()
    let reasons = [
      200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 408: "Request Timeout",
      413: "Payload Too Large", 431: "Request Header Fields Too Large",
    ]
    let bytes = Data(body.utf8)
    var text = "HTTP/1.1 \(status) \(reasons[status] ?? "")\r\n"
    if !bytes.isEmpty { text += "Content-Type: application/json\r\n" }
    text += "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
    connection.end(Data(text.utf8) + bytes)
  }
}

/// `URLSearchParams.get` for each name: the first value, `+` as a space, percent-decoded.
private func queryItems(_ target: String) -> [String: String] {
  guard let start = target.firstIndex(of: "?") else { return [:] }
  let query = target[target.index(after: start)...].prefix { $0 != "#" }
  var items: [String: String] = [:]
  for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    func decode(_ text: Substring) -> String {
      let spaced = text.replacingOccurrences(of: "+", with: " ")
      return spaced.removingPercentEncoding ?? spaced
    }
    let name = decode(parts[0])
    if items[name] == nil { items[name] = parts.count > 1 ? decode(parts[1]) : "" }
  }
  return items
}

/// A `Transfer-Encoding: chunked` body as it arrives (Node's `http.request` without a Content-Length sends one).
private struct ChunkedBody {
  enum Progress { case more, done, invalid, tooLarge }
  private var pending = Data()
  /// Bytes left of the chunk being read, then its CRLF; nil while a size line is expected.
  private var left: Int?

  /// Moves complete chunks into `body`. Neither the body nor what waits in `pending` may grow past `limit`, so a chunk
  /// size larger than what is left of it is refused before its bytes are buffered (TS caps the running size the same).
  mutating func push(_ bytes: Data, into body: inout Data, limit: Int) -> Progress {
    pending.append(bytes)
    while true {
      let room = limit - body.count
      if let size = left {
        // The chunk and its CRLF; `size` is at most `room`, so this cannot overflow.
        guard pending.count >= size + 2 else { return pending.count > room + 2 ? .tooLarge : .more }
        guard pending[pending.startIndex + size] == 0x0D, pending[pending.startIndex + size + 1] == 0x0A else {
          return .invalid
        }
        body.append(pending.prefix(size))
        pending = Data(pending.dropFirst(size + 2))
        left = nil
        continue
      }
      guard let end = pending.firstRange(of: Data("\r\n".utf8)) else {
        // A size line is a few hex digits; one this long is no chunked body.
        return pending.count > 1024 ? .invalid : .more
      }
      let line = String(decoding: pending[..<end.lowerBound], as: UTF8.self)
      let digits = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
      guard digits.wholeMatch(of: /[0-9A-Fa-f]{1,16}/) != nil, let size = UInt64(digits, radix: 16) else {
        return .invalid
      }
      guard size <= UInt64(room) else { return .tooLarge }
      pending = Data(pending[end.upperBound...])
      // The last chunk: trailers are not read.
      if size == 0 { return .done }
      left = Int(size)
    }
  }
}
