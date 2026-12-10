// Replays Vectors/system-proxy.json (src/main/system-proxy.vectors.test.ts): `scutil --proxy` and PAC answers read,
// the variables a proxy gives, and putting them into an environment. Following the system proxy is replayed in
// WaviCoreTests/SystemProxyFollowerTests.swift.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("system-proxy", as: JSONValue.self)

private func strings(_ value: JSONValue?) -> [String: String] {
  (value?.object ?? [:]).compactMapValues(\.string)
}

private func proxy(_ value: JSONValue?) -> SystemProxy {
  SystemProxy(
    https: value?["https"]?.string, http: value?["http"]?.string, socks: value?["socks"]?.string,
    exceptions: value?["exceptions"]?.array?.compactMap(\.string) ?? [], pacOnly: value?["pacOnly"]?.bool ?? false)
}

@Test func scutilOutputMatchesTheTS() {
  for item in vectors["scutil"]?.array ?? [] {
    #expect(SystemProxy.parseScutil(item["text"]?.string ?? "") == proxy(item["out"]), "\(item["name"]?.string ?? "")")
  }
}

@Test func pacAnswersMatchTheTS() {
  for item in vectors["pac"]?.array ?? [] {
    #expect(
      SystemProxy.proxyOfPac(item["answer"]?.string ?? "") == proxy(item["out"]), "\(item["answer"]?.string ?? "")")
  }
}

@Test func proxyVariablesMatchTheTS() {
  for (i, item) in (vectors["env"]?.array ?? []).enumerated() {
    #expect(proxy(item["proxy"]).env == strings(item["out"]), "env #\(i)")
  }
}

@Test func applyingMatchesTheTS() {
  for item in vectors["apply"]?.array ?? [] {
    var env = strings(item["env"])
    SystemProxy.apply(strings(item["next"]), to: &env, ownNoProxy: item["own"]?.string)
    #expect(env == strings(item["out"]), "\(item["name"]?.string ?? "")")
  }
}

@Test func proxyEnvMatchesTheTS() {
  for (i, item) in (vectors["has"]?.array ?? []).enumerated() {
    #expect(SystemProxy.hasProxyEnv(strings(item["env"])) == item["out"]?.bool, "has #\(i)")
  }
}
