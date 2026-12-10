// Replays Vectors/browser-ports.json (src/shared/browser.vectors.test.ts): ps / lsof parsing, the process tree, tag
// labels, the agent-CLI filter, merging, sessionListener and change detection, as the TS computes them.
import Foundation
import Testing

@testable import WaviKit

private let v = Vectors.load("browser-ports", as: JSONValue.self)

/// A vector number: NaN and the infinities are written as their names.
private func number(_ value: JSONValue?) -> Double? {
  switch value {
  case .number(let n)?: n
  case .string("NaN")?: .nan
  case .string("Infinity")?: .infinity
  case .string("-Infinity")?: -.infinity
  default: nil
  }
}

private func int(_ value: JSONValue?) -> Int { Int(value?.number ?? .nan) }

private func process(_ value: JSONValue) -> PsProcess {
  PsProcess(pid: int(value["pid"]), ppid: int(value["ppid"]), args: value["args"]?.string ?? "")
}

private func port(_ value: JSONValue) -> ListeningPort {
  ListeningPort(
    port: int(value["port"]), pid: int(value["pid"]), host: value["host"]?.string ?? "",
    label: value["label"]?.string ?? "")
}

private func ports(_ value: JSONValue?) -> [ListeningPort] { (value?.array ?? []).map(port) }

private func cases(_ name: String, count: Int) -> [JSONValue] {
  let list = v[name]?.array ?? []
  #expect(list.count == count, "\(name)")
  return list
}

@Suite struct ListeningPortsTests {
  @Test func psLinesParseAsTheTSParsesThem() {
    for item in cases("parsePs", count: 21) {
      let input = item["input"]?.string ?? ""
      #expect(ListeningPorts.parsePs(input) == (item["out"]?.array ?? []).map(process), "\(input.debugDescription)")
    }
  }

  @Test func processTreesMatchTheTS() {
    for item in cases("processTree", count: 12) {
      let processes = (item["processes"]?.array ?? []).map(process)
      let root = int(item["root"])
      #expect(
        ListeningPorts.processTree(processes, root: root) == (item["out"]?.array ?? []).map(process), "root \(root)")
    }
  }

  @Test func lsofListenersMatchTheTS() throws {
    for item in cases("parseLsofListen", count: 17) {
      let input = item["input"]?.string ?? ""
      let got = ListeningPorts.parseLsofListen(input)
      let want = item["out"]?.array ?? []
      #expect(got.count == want.count, "\(input.debugDescription)")
      for (listener, expected) in zip(got, want) {
        let pid = try #require(number(expected["pid"]))
        #expect(listener.pid == pid || (listener.pid.isNaN && pid.isNaN), "\(input.debugDescription)")
        #expect(listener.port == int(expected["port"]), "\(input.debugDescription)")
        #expect(listener.host == expected["host"]?.string, "\(input.debugDescription)")
      }
    }
  }

  @Test func urlsMergesAndChangesMatchTheTS() {
    for item in cases("portUrl", count: 5) {
      #expect(ListeningPorts.url(port(item["port"]!)) == item["out"]?.string)
    }
    for item in cases("mergePorts", count: 7) {
      let lists = (item["lists"]?.array ?? []).map { ports($0) }
      #expect(ListeningPorts.merge(lists) == ports(item["out"]), "\(lists)")
    }
    for item in cases("portsChanged", count: 13) {
      let a = ports(item["a"])
      let b = ports(item["b"])
      #expect(ListeningPorts.changed(a, b) == item["out"]?.bool, "\(a) \(b)")
    }
  }

  @Test func serverLabelsMatchTheTS() {
    for item in cases("serverLabel", count: 181) {
      let args = item["args"]?.string ?? ""
      #expect(ListeningPorts.serverLabel(args) == item["out"]?.string, "\(args.debugDescription)")
    }
  }

  /// Every agent's binary (and DeepSeek Harness's separate TUI) is the TS's list, and each is recognised.
  @Test func agentCliMatchesTheTS() {
    let binaries = (v["agentBinaries"]?.array ?? []).compactMap(\.string)
    #expect(Set(binaries.map(\.jsKey)) == ListeningPorts.agentBinaries)
    #expect(binaries.count == 21)
    for item in cases("isAgentCli", count: 172) {
      let args = item["args"]?.string ?? ""
      #expect(ListeningPorts.isAgentCli(args) == item["out"]?.bool, "\(args.debugDescription)")
    }
  }

  /// Integer pids replay through the Swift signature; every other value the TS refuses (a fraction, NaN, a string,
  /// null, a boolean) cannot be passed to it, and the TS answers null for each.
  @Test func sessionListenerMatchesTheTS() {
    for item in cases("sessionListener", count: 16) {
      let list = ports(item["ports"])
      let want = item["out"].flatMap { $0 == .null ? nil : port($0) }
      if item["kind"]?.string == "number", let pid = item["pid"]?.number, let whole = Int(exactly: pid) {
        #expect(ListeningPorts.sessionListener(list, pid: whole) == want, "\(pid)")
      } else {
        #expect(want == nil, "\(String(describing: item["pid"]))")
      }
    }
  }
}
