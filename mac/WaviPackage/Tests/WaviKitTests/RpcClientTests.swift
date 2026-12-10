// RpcClient (driver.ts `RpcClient`): ids, response matching, timeouts through the injected scheduler, failAll on close,
// a failed write, and the `jsonrpc` envelope.
import Testing

@testable import WaviKit

@MainActor
private final class Harness {
  var written: [JSONObject] = []
  var writable = true
  var timers: [(ms: Int, fire: @MainActor () -> Void, cancelled: Bool)] = []
  var outcomes: [String: RpcOutcome] = [:]
  private(set) var client: RpcClient!

  init(jsonrpc: Bool = false, firstId: Int = 7) {
    client = RpcClient(
      write: { [unowned self] message in
        guard writable else { return false }
        written.append(message)
        return true
      },
      jsonrpc: jsonrpc,
      schedule: { [unowned self] ms, fire in
        let index = timers.count
        timers.append((ms, fire, false))
        return { [unowned self] in timers[index].cancelled = true }
      },
      firstId: firstId)
  }

  func request(_ name: String, method: String = "m", params: OrderedJSON? = nil, timeoutMs: Int? = nil) {
    client.request(method, params: params, timeoutMs: timeoutMs) { [unowned self] outcome in
      #expect(outcomes[name] == nil, "\(name) completes once")
      outcomes[name] = outcome
    }
  }

  func text(_ i: Int) -> String { OrderedJSON.object(written[i]).stringify() }
}

private func message(_ text: String) -> JSONObject { OrderedJSON.parse(text)!.object! }

@MainActor
@Suite struct RpcClientTests {
  @Test func requestsCountFromTheFirstIdAndMatchTheirResponses() {
    let h = Harness()
    h.request("a", method: "thread/start", params: .fields([("cwd", .string("/r"))]))
    h.request("b", method: "turn/start")
    #expect(h.text(0) == #"{"id":7,"method":"thread/start","params":{"cwd":"/r"}}"#)
    #expect(h.text(1) == #"{"id":8,"method":"turn/start"}"#)
    // Out of order; the second one's error.
    #expect(h.client.handle(message(#"{"id":8,"error":{"code":-1,"message":"busy"}}"#)))
    #expect(h.outcomes["b"] == .failed("busy"))
    #expect(h.client.handle(message(#"{"id":7,"result":{"thread":{"id":"t"}}}"#)))
    #expect(h.outcomes["a"] == .ok(.fields([("thread", .fields([("id", .string("t"))]))])))
    // Answered already, another client's id, not a response, a request from the agent.
    #expect(!h.client.handle(message(#"{"id":7,"result":null}"#)))
    #expect(!h.client.handle(message(#"{"id":99,"result":{}}"#)))
    #expect(!h.client.handle(message(#"{"id":9}"#)))
    #expect(!h.client.handle(message(#"{"id":9,"method":"item/approve","params":{}}"#)))
  }

  @Test func resultsAndErrorsAsTheTsReadsThem() {
    let h = Harness(firstId: 1)
    h.request("none")
    h.request("null")
    h.request("bare")
    h.request("string id")
    #expect(h.client.handle(message(#"{"id":1,"error":{"code":1}}"#)))
    #expect(h.outcomes["none"] == .failed("error"))
    #expect(h.client.handle(message(#"{"id":2,"result":null}"#)))
    #expect(h.outcomes["null"] == .ok(.null))
    #expect(h.client.handle(message(#"{"id":3,"error":"nope"}"#)))
    #expect(h.outcomes["bare"] == .ok(nil))
    // The TS keys by String(id): "4" answers 4.
    #expect(h.client.handle(message(#"{"id":"4","result":1}"#)))
    #expect(h.outcomes["string id"] == .ok(.number(1)))
  }

  @Test func timesOutThroughTheScheduler() {
    let h = Harness()
    h.request("slow", method: "session/new", timeoutMs: 30_000)
    h.request("untimed", timeoutMs: 0)
    #expect(h.timers.count == 1)
    #expect(h.timers[0].ms == 30_000)
    h.timers[0].fire()
    #expect(h.outcomes["slow"] == .failed("session/new timed out"))
    // Late: no longer ours.
    #expect(!h.client.handle(message(#"{"id":7,"result":{}}"#)))
    #expect(h.outcomes["untimed"] == nil)

    h.request("fast", timeoutMs: 5)
    #expect(h.client.handle(message(#"{"id":9,"result":true}"#)))
    #expect(h.outcomes["fast"] == .ok(.bool(true)))
    #expect(h.timers[1].cancelled, "a response cancels its timer")
    h.timers[1].fire()
    #expect(h.outcomes["fast"] == .ok(.bool(true)))
  }

  @Test func failsEverythingOnClose() {
    let h = Harness()
    h.request("a", timeoutMs: 100)
    h.request("b")
    h.client.failAll("closed")
    #expect(h.outcomes["a"] == .failed("closed"))
    #expect(h.outcomes["b"] == .failed("closed"))
    #expect(h.timers[0].cancelled)
    #expect(!h.client.handle(message(#"{"id":7,"result":{}}"#)))
    h.client.failAll("again")
    #expect(h.outcomes["a"] == .failed("closed"))
  }

  @Test func aFailedWriteFailsTheRequest() {
    let h = Harness()
    h.writable = false
    h.request("a", timeoutMs: 100)
    #expect(h.outcomes["a"] == .failed("the agent is not running"))
    #expect(h.timers[0].cancelled)
    #expect(!h.client.notify("x"))
    #expect(!h.client.respond(.number(1), result: nil))
  }

  @Test func wrapsJsonrpcOnlyWhenAsked() {
    let plain = Harness()
    plain.client.notify("initialized")
    plain.client.notify("n", params: .fields([("a", .number(1))]))
    plain.client.respond(.number(100), result: .fields([("decision", .string("accept"))]))
    plain.client.respond(.string("r"), result: nil)
    plain.client.respondError(.number(5), code: -32601, message: "unknown")
    #expect(
      (0..<5).map(plain.text) == [
        #"{"method":"initialized"}"#, #"{"method":"n","params":{"a":1}}"#,
        #"{"id":100,"result":{"decision":"accept"}}"#, #"{"id":"r"}"#,
        #"{"id":5,"error":{"code":-32601,"message":"unknown"}}"#,
      ])

    let rpc = Harness(jsonrpc: true, firstId: 1)
    rpc.request("a", method: "initialize", params: .fields([("protocolVersion", .number(1))]))
    rpc.client.notify("session/cancel", params: .fields([("sessionId", .string("s"))]))
    rpc.client.respond(.number(3), result: .null)
    rpc.client.respondError(.number(4), code: -32603, message: "no")
    #expect(
      (0..<4).map(rpc.text) == [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}"#,
        #"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"s"}}"#,
        #"{"jsonrpc":"2.0","id":3,"result":null}"#,
        #"{"jsonrpc":"2.0","id":4,"error":{"code":-32603,"message":"no"}}"#,
      ])
  }

  @Test func asyncRequest() async {
    let h = Harness()
    let task = Task { await h.client.request("ping", params: nil) }
    for _ in 0..<1000 where h.written.isEmpty { await Task.yield() }
    #expect(h.written.count == 1)
    // Unblocks the request when the write never came.
    if !h.client.handle(message(#"{"id":7,"result":"pong"}"#)) { h.client.failAll("not written") }
    #expect(await task.value == .ok(.string("pong")))
  }

  @Test func randomFirstIds() {
    let ids = (0..<4).map { _ -> Double in
      var id: Double = 0
      let client = RpcClient(
        write: {
          id = $0["id"]?.number ?? 0
          return true
        }, jsonrpc: false, schedule: { _, _ in {} })
      client.request("m", params: nil) { _ in }
      return id
    }
    #expect(ids.allSatisfy { $0 >= 1 && $0 < Double(1 << 47) })
    #expect(Set(ids).count > 1)
  }

  @Test func classifiesMessages() {
    #expect(RpcClient.isResponse(message(#"{"id":1,"result":null}"#)))
    #expect(RpcClient.isResponse(message(#"{"id":"x","error":{}}"#)))
    #expect(!RpcClient.isResponse(message(#"{"id":null,"result":1}"#)))
    #expect(!RpcClient.isResponse(message(#"{"id":1,"method":"m","result":1}"#)))
    #expect(!RpcClient.isResponse(message(#"{"id":1}"#)))
    #expect(RpcClient.isServerRequest(message(#"{"id":0,"method":"fs/read"}"#)))
    #expect(!RpcClient.isServerRequest(message(#"{"method":"note"}"#)))
    #expect(!RpcClient.isServerRequest(message(#"{"id":1,"method":3}"#)))
  }
}
