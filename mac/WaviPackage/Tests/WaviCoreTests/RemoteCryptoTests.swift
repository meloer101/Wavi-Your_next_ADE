// The phone link's cryptography (PRD F22) byte for byte against the Mac's TS: src/shared/remote-vectors.json (what the
// iPhone app's CryptoTests replay too) and the edge cases of WaviKitTests/Vectors/remote-crypto.json
// (src/main/remote/crypto.vectors.test.ts).
import CryptoKit
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..")
  .standardized

private func json(_ path: String) throws -> JSONObject {
  let text = try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
  return try #require(OrderedJSON.parse(text)?.object)
}

private func hex(_ data: Data?) -> String? { data.map { $0.map { String(format: "%02x", $0) }.joined() } }

private func bytes(_ hex: String) -> Data {
  var out = Data()
  var i = hex.startIndex
  while i < hex.endIndex {
    let next = hex.index(i, offsetBy: 2)
    out.append(UInt8(hex[i..<next], radix: 16)!)
    i = next
  }
  return out
}

private func s(_ o: JSONObject?, _ key: String) -> String { o?[key]?.string ?? "" }

@Test func x25519AndPairingMatchTheTS() throws {
  let v = try json("src/shared/remote-vectors.json")["x25519"]?.object
  let mac = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(s(v, "macSecret")))
  let identity = RemoteCrypto.Identity(privateKey: mac)
  #expect(identity.publicKey == s(v, "macPublicB64u"))
  #expect(hex(RemoteCrypto.sharedSecret(mac, s(v, "phonePublicB64u"))) == s(v, "shared"))
  #expect(
    hex(RemoteCrypto.pairingKey(mac, phonePublic: s(v, "phonePublicB64u"), code: s(v, "code"))) == s(v, "pairingKey"))
  // The phone gets the same key from its side.
  let phone = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(s(v, "phoneSecret")))
  #expect(
    hex(RemoteCrypto.pairingKey(phone, phonePublic: s(v, "macPublicB64u"), code: s(v, "code"))) == s(v, "pairingKey"))
}

@Test func sealMatchesTheTS() throws {
  for item in try json("src/shared/remote-vectors.json")["seal"]?.array ?? [] {
    let o = item.object
    let key = bytes(s(o, "key"))
    let counter = UInt64(o?["counter"]?.number ?? -1)
    let sealed = RemoteCrypto.seal(key: key, counter: counter, Data(s(o, "plaintext").utf8))
    #expect(hex(sealed) == s(o, "sealed"))
    #expect(RemoteCrypto.open(key: key, counter: counter, sealed) == Data(s(o, "plaintext").utf8))
    #expect(RemoteCrypto.open(key: key, counter: counter + 1, sealed) == nil)
    #expect(RemoteCrypto.open(key: key, counter: counter, sealed.prefix(15)) == nil)
  }
}

@Test func pakeMatchesTheTS() throws {
  let v = try json("src/shared/remote-vectors.json")["pake"]?.object
  #expect(hex(RemoteCrypto.pakeBase(s(v, "code"))) == s(v, "base"))
  let reply = try #require(
    RemoteCrypto.pakeReply(
      code: s(v, "code"), a: RemoteCrypto.b64u(bytes(s(v, "a"))), macPublic: s(v, "macPublicB64u"), y: bytes(s(v, "y")))
  )
  #expect(reply.b == s(v, "bB64u"))
  #expect(reply.box == s(v, "boxB64u"))
  // The phone's side: x·B, the same key, the Mac's public key in the box.
  let shared = try #require(RemoteCrypto.multiply(bytes(s(v, "x")), RemoteCrypto.fromB64u(reply.b)!))
  let key = RemoteCrypto.hkdf(shared, salt: bytes(s(v, "a")) + RemoteCrypto.fromB64u(reply.b)!, info: "wavi pake v1")
  #expect(hex(key) == s(v, "key"))
}

@Test func sessionMatchesTheTS() throws {
  let v = try json("src/shared/remote-vectors.json")["session"]?.object
  let secret = bytes(s(v, "secret"))
  let serverNonce = bytes(s(v, "serverNonce"))
  let clientNonce = bytes(s(v, "clientNonce"))
  let proof = RemoteCrypto.authProof(secret: secret, serverNonce: serverNonce, clientNonce: clientNonce)
  #expect(hex(proof) == s(v, "proof"))
  #expect(RemoteCrypto.proofMatches(proof, proof))
  #expect(!RemoteCrypto.proofMatches(proof, proof.prefix(31)))
  #expect(!RemoteCrypto.proofMatches(proof, nil))
  var flipped = proof
  flipped[0] ^= 1
  #expect(!RemoteCrypto.proofMatches(proof, flipped))
  let keys = RemoteCrypto.sessionKeys(secret: secret, serverNonce: serverNonce, clientNonce: clientNonce)
  #expect(hex(keys.fromPhone) == s(v, "fromPhone"))
  #expect(hex(keys.toPhone) == s(v, "toPhone"))
  // The phone seals with fromPhone; the Mac's cipher opens with it, in order and once.
  let frames = (v?["frames"]?.array ?? []).compactMap(\.string).map(bytes)
  let plaintexts = (v?["framePlaintexts"]?.array ?? []).compactMap(\.string)
  var phone = FrameCipher(sendKey: keys.fromPhone, receiveKey: keys.toPhone)
  for (frame, text) in zip(frames, plaintexts) {
    #expect(hex(phone.seal(try #require(OrderedJSON.parse(text)))) == hex(frame))
  }
  var mac = FrameCipher(sendKey: keys.toPhone, receiveKey: keys.fromPhone)
  #expect(mac.open(frames[1])?.stringify() == plaintexts[1])
  // Counters only go up: the older frame, and the same one again, are refused.
  #expect(mac.open(frames[0]) == nil)
  #expect(mac.open(frames[1]) == nil)
  var tampered = frames[0]
  tampered[tampered.count - 1] ^= 1
  var fresh = FrameCipher(sendKey: keys.toPhone, receiveKey: keys.fromPhone)
  #expect(fresh.open(tampered) == nil)
  #expect(fresh.open(frames[0].prefix(23)) == nil)
  // A counter past 2^53 - 1 is refused (Number.isSafeInteger).
  var big = Data([0x00, 0x20, 0, 0, 0, 0, 0, 0])
  big += RemoteCrypto.seal(key: keys.fromPhone, counter: 1 << 53, Data("{}".utf8))
  #expect(fresh.open(big) == nil)
  #expect(fresh.open(frames[0])?.stringify() == plaintexts[0])
}

private let edges = try! json("mac/WaviPackage/Tests/WaviKitTests/Vectors/remote-crypto.json")

@Test func identityPem() throws {
  let mac = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(s(edges, "macSecret")))
  let pems = (edges["pems"]?.array ?? []).compactMap(\.object)
  #expect(RemoteCrypto.identityToPem(RemoteCrypto.Identity(privateKey: mac)) == s(pems.first, "text"))
  for pem in pems {
    #expect(
      RemoteCrypto.identityFromPem(s(pem, "text"))?.publicKey == pem["publicKeyB64u"]?.string, "\(s(pem, "text"))")
  }
  let fresh = RemoteCrypto.newIdentity()
  #expect(RemoteCrypto.identityFromPem(RemoteCrypto.identityToPem(fresh))?.publicKey == fresh.publicKey)
}

@Test func sharedSecretOfBadPeers() throws {
  let mac = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(s(edges, "macSecret")))
  for peer in (edges["peers"]?.array ?? []).compactMap(\.object) {
    #expect(hex(RemoteCrypto.sharedSecret(mac, s(peer, "peer"))) == peer["shared"]?.string, "\(s(peer, "peer"))")
  }
}

@Test func pakeReplyToBadAndGoodA() throws {
  let pake = edges["pake"]?.object
  for c in (edges["pakes"]?.array ?? []).compactMap(\.object) {
    let reply = RemoteCrypto.pakeReply(
      code: s(pake, "code"), a: c["a"]?.string, macPublic: s(c, "key"), y: bytes(s(pake, "y")))
    let want = c["out"]?.object
    #expect(reply?.b == want?["b"]?.string, "\(c["a"].map { $0.stringify() } ?? "")")
    #expect(reply?.box == want?["box"]?.string, "\(c["a"].map { $0.stringify() } ?? "")")
  }
  // Without a fixed y, two replies to the same `a` differ, and each opens with its own key.
  let a = try #require((edges["pakes"]?.array?.first?.object)?["a"]?.string)
  let one = try #require(RemoteCrypto.pakeReply(code: s(pake, "code"), a: a, macPublic: "k"))
  let two = try #require(RemoteCrypto.pakeReply(code: s(pake, "code"), a: a, macPublic: "k"))
  #expect(one.b != two.b)
}
