// Replays Vectors/remote.json (src/shared/remote.vectors.test.ts): the phone protocol's validation (PRD F22).
import Foundation
import Testing

@testable import WaviKit

@Test(arguments: OrderedCase.list("remote", "codes"))
private func pairingCode(_ c: OrderedCase) throws {
  #expect(Remote.formatPairingCode(try #require(c["code"]?.string)) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote", "links"))
private func pairingLink(_ c: OrderedCase) throws {
  let o = try #require(c["offer"]?.object)
  let offer = PairingOffer(
    name: try #require(o["name"]?.string), urls: (o["urls"]?.array ?? []).compactMap(\.string),
    code: try #require(o["code"]?.string), key: try #require(o["key"]?.string))
  #expect(offer.json.stringify() == o.json.stringify())
  #expect(Remote.pairingLink(offer) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote", "requests"))
private func phoneRequest(_ c: OrderedCase) {
  #expect(OrderedJSON.text(Remote.parsePhoneRequest(c["input"])?.json) == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote", "results") + OrderedCase.list("remote", "loneSurrogates"))
private func remoteResult(_ c: OrderedCase) {
  #expect(OrderedJSON.text(Remote.parseRemoteResult(c["input"])?.json) == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote", "windows"))
private func windowSessions(_ c: OrderedCase) {
  #expect(OrderedJSON.text(Remote.parseWindowSessions(c["input"])?.json) == OrderedJSON.text(c["out"]))
}

/// The photo size limit by hand: its cases are 14 M characters, too long for the vector file's run packing.
@Test func photoSizeLimit() {
  let most = (Remote.Limits.photoBytes + 2) / 3 * 4
  func send(_ count: Int) -> OrderedJSON {
    .fields([
      ("id", .number(4)), ("type", .string("send")), ("session", .string("s1")), ("text", .string("")),
      ("photos", .array([.fields([("data", .string(String(repeating: "A", count: count)))])])),
    ])
  }
  #expect(Remote.parsePhoneRequest(send(most)) != nil)
  #expect(Remote.parsePhoneRequest(send(most + 1)) == nil)
  // The smallest Int has no `abs`.
  #expect(
    Remote.parsePhoneRequest(
      OrderedJSON.parse(#"{"id":1,"type":"terminal-scroll","session":"s1","rows":-9223372036854775808}"#)) == nil)
}

extension JSONObject {
  fileprivate var json: OrderedJSON { .object(self) }
}
