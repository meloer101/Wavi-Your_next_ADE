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

  /// Creates `socketDir` (0700) and listens on `hook.sock` in it, replacing a socket file a crashed run left.
  init(socketDir: String, token: String, handler: @escaping Handler) throws {
    try FileManager.default.createDirectory(
      atPath: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    chmod(socketDir, 0o700)
    socketPath = (socketDir as NSString).appendingPathComponent(hookSocketName)
    self.token = Data(token.utf8)
    self.handler = handler
    unlink(socketPath)
    fd = try listenUnix(socketPath)
    chmod(socketPath, 0o600)
    identity = fileIdentity(socketPath)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    let fd = fd
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    self.source = source
  }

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
      let connection = HookConnection(fd: client, server: self)
      let key = ObjectIdentifier(connection)
      connections[key] = connection
      connection.connection.onClose = { [weak self] in self?.connections[key] = nil }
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
  private var done = false

  init(fd: Int32, server: HookServer) {
    connection = Connection(fd: fd)
    self.server = server
    connection.onBytes = { [unowned self] bytes in receive(bytes) }
  }

  private func receive(_ bytes: UnsafeRawBufferPointer) {
    guard !done else { return }
    if request == nil {
      head.append(contentsOf: bytes)
      guard let end = head.firstRange(of: Data("\r\n\r\n".utf8)) else {
        if head.count > maxHeadBytes { respond(431) }
        return
      }
      let rest = head[end.upperBound...]
      guard let text = String(data: head[..<end.lowerBound], encoding: .utf8), readHead(text) else { return }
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
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      // Node joins repeated headers it does not know with ", ".
      headers[name] = headers[name].map { "\($0), \(value)" } ?? value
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
    if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
      chunked = ChunkedBody()
    } else {
      bodyLeft = Int(headers["content-length"] ?? "0") ?? 0
      if bodyLeft! > hookMaxBodyBytes {
        respond(413)
        return false
      }
    }
    return true
  }

  private func take(_ bytes: Data) {
    if var chunked {
      switch chunked.push(bytes, into: &body) {
      case .more:
        self.chunked = chunked
        if body.count > hookMaxBodyBytes { respond(413) }
      case .done: finish()
      case .invalid: respond(400)
      }
      return
    }
    guard let left = bodyLeft else { return }
    let part = bytes.prefix(left)
    body.append(part)
    bodyLeft = left - part.count
    if bodyLeft == 0 { finish() }
  }

  private func finish() {
    guard var request, !done else { return }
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
    let reasons = [
      200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 413: "Payload Too Large",
      431: "Request Header Fields Too Large",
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
  enum Progress { case more, done, invalid }
  private var pending = Data()
  /// Bytes left of the chunk being read, then its CRLF; nil while a size line is expected.
  private var left: Int?

  mutating func push(_ bytes: Data, into body: inout Data) -> Progress {
    pending.append(bytes)
    while true {
      if let size = left {
        guard pending.count >= size + 2 else { return .more }
        body.append(pending.prefix(size))
        pending = Data(pending.dropFirst(size + 2))
        left = nil
        continue
      }
      guard let end = pending.firstRange(of: Data("\r\n".utf8)) else { return .more }
      let line = String(decoding: pending[..<end.lowerBound], as: UTF8.self)
      guard let size = Int(line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
        return .invalid
      }
      pending = Data(pending[end.upperBound...])
      // The last chunk: trailers are not read.
      if size == 0 { return .done }
      left = size
    }
  }
}
