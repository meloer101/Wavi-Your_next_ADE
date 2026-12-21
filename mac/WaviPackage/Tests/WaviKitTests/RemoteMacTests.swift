// Replays Vectors/remote-index.json (src/main/remote/index.vectors.test.ts): 设置 · 手机's status from the server's
// state, the Mac's addresses and names and the paired devices, plus the window commands' timeouts.
import Testing

@testable import WaviKit

@Test(arguments: OrderedCase.list("remote-index", "statuses"))
func statusMatchesTheTS(_ c: OrderedCase) {
  let interfaces = (c["interfaces"]?.array ?? []).map { item in
    NetworkAddress(
      address: item.object?["address"]?.string ?? "", ipv4: item.object?["family"]?.string == "IPv4",
      isInternal: item.object?["internal"] == .bool(true))
  }
  let macName =
    c["scutil"]?.string.flatMap { Remote.computerName(scutil: $0) }
    ?? Remote.macName(hostName: c["hostname"]?.string ?? "")
  // Not JSON keeps the name known before, which is none in a fresh run.
  let tailscaleName = c["tailscale"]?.string.flatMap { Remote.tailscaleName(statusJSON: $0) ?? nil }
  let port = Int(c["port"]?.number ?? 0)
  let startError = c["startError"]?.string
  let running = c["enabled"] == .bool(true) && startError == nil
  let shown = c["withCode"] == .bool(true) || c["hasCode"] == .bool(true)
  let locked = c["locked"] == .bool(true)
  let server =
    running
    ? RemoteServerFacts(
      listening: true, runningPort: port, code: shown && !locked ? ("4KX92Q", 1_700_000_300_000) : nil,
      pairingLocked: locked, online: Set((c["online"]?.array ?? []).compactMap(\.string)))
    : nil
  let devices = (c["devices"]?.array ?? []).map { d in
    StoredDevice(
      id: d.object?["id"]?.string ?? "", name: d.object?["name"]?.string ?? "", secret: "",
      lastSeenAt: d.object?["lastSeenAt"]?.number)
  }
  let status = Remote.status(
    port: port, error: c["enabled"] == .bool(true) ? startError : nil, server: server, interfaces: interfaces,
    tailscaleName: tailscaleName, macName: macName, key: "MAC-PUBLIC-KEY", devices: devices)
  #expect(status.json.stringify() == OrderedJSON.text(c["out"]))
}

@Test func tailscaleStatusReading() {
  #expect(Remote.tailscaleName(statusJSON: #"{"Self":{"DNSName":"a.ts.net."}}"#) == .some("a.ts.net"))
  #expect(Remote.tailscaleName(statusJSON: #"{"Self":{"DNSName":""}}"#) == .some(nil))
  #expect(Remote.tailscaleName(statusJSON: "stopped") == nil)
}

@Test func windowCommandsWaitAsLongAsTheTS() {
  #expect(RemoteWindowCommand.archive(session: "s").timeoutMs == 120_000)
  #expect(RemoteWindowCommand.open(session: "s").timeoutMs == 8_000)
  #expect(RemoteWindowCommand.interrupt(session: "s").timeoutMs == 8_000)
  #expect(RemoteWindowCommand.send(session: "s", text: "", paths: []).timeoutMs == 30_000)
  let request = RemoteNewSession(
    project: "p", workdir: .worktree, agent: .claude, base: "", branch: "b", prompt: nil, model: "", task: nil)
  var withPhotos = request
  withPhotos.photos = [RemotePhoto(data: "AAAA", name: "a.pdf")]
  guard case .newSession(let kept, let paths) = RemoteWindowCommand.newSession(from: withPhotos, paths: ["/t/a.pdf"])
  else {
    Issue.record("not a new-session command")
    return
  }
  #expect(kept.base == nil && kept.branch == "b" && kept.model == nil)
  // The photos go on as files, not as their bytes.
  #expect(kept.photos.isEmpty && paths == ["/t/a.pdf"])
  #expect(RemoteWindowCommand.commands(session: "s").timeoutMs == 8_000)
  #expect(RemoteWindowCommand.newSession(from: request).timeoutMs == 60_000)
}
