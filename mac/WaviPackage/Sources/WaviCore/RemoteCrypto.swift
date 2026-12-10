// The phone link's cryptography (PRD F22): the port of src/main/remote/crypto.ts, which holds the protocol description.
// CryptoKit for X25519, HKDF-SHA256, HMAC-SHA256 and AES-256-GCM; libsodium's ristretto255 group (the iPhone app's
// local package ios/Packages/Ristretto255, ISC) for the typed-code PAKE, which CryptoKit lacks. Byte for byte against
// src/shared/remote-vectors.json and the edge cases of Vectors/remote-crypto.json (RemoteCryptoTests).
import CRistretto255
import CryptoKit
import Foundation
import WaviKit

public enum RemoteCrypto {
  static let pairInfo = "wavi pair v1"
  static let pakeInfo = "wavi pake v1"
  static let authInfo = "wavi auth v1"
  static let sessionInfo = "wavi session v1"
  static let tag = 16

  public static func b64u(_ data: Data) -> String { Remote.base64url(data) }

  /// base64url → bytes of exactly `count` (any length when nil), or nil.
  public static func fromB64u(_ text: String?, count: Int? = nil) -> Data? { Remote.fromBase64url(text, count: count) }

  public static func random(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    precondition(SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess, "no random bytes")
    return Data(bytes)
  }

  // MARK: Identity

  /// The Mac's X25519 key pair: what the QR code carries is `publicKey` (raw 32 bytes, base64url).
  public struct Identity: Sendable {
    public let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKey: String { RemoteCrypto.b64u(privateKey.publicKey.rawRepresentation) }

    public init(privateKey: Curve25519.KeyAgreement.PrivateKey) { self.privateKey = privateKey }
  }

  public static func newIdentity() -> Identity { Identity(privateKey: Curve25519.KeyAgreement.PrivateKey()) }

  /// PKCS #8 DER of an X25519 private key, before its 32 bytes (RFC 8410).
  static let pkcs8Prefix = Data([
    0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x04, 0x22, 0x04, 0x20,
  ])
  static let pemBegin = "-----BEGIN PRIVATE KEY-----"
  static let pemEnd = "-----END PRIVATE KEY-----"

  /// `privateKey.export({ format: 'pem', type: 'pkcs8' })`: the identity file's text.
  public static func identityToPem(_ identity: Identity) -> String {
    let der = pkcs8Prefix + identity.privateKey.rawRepresentation
    let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    return "\(pemBegin)\n\(body)\n\(pemEnd)\n"
  }

  /// The identity file's text → the identity, or nil when it is not an X25519 PKCS #8 key (Node reads more PEM forms
  /// than this: a PKCS #8 v2 key with its public key attached is refused here; Wavi never writes one).
  public static func identityFromPem(_ pem: String) -> Identity? {
    guard let begin = pem.range(of: pemBegin), let end = pem.range(of: pemEnd, range: begin.upperBound..<pem.endIndex)
    else { return nil }
    let body = pem[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
    guard let der = Data(base64Encoded: String(body)), der.count == pkcs8Prefix.count + 32,
      der.prefix(pkcs8Prefix.count) == pkcs8Prefix,
      let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: der.suffix(32))
    else { return nil }
    return Identity(privateKey: key)
  }

  /// X25519 with a peer's raw public key (base64url); nil when the key is not one or the result is all zero (a
  /// low-order point), as OpenSSL refuses it.
  public static func sharedSecret(_ own: Curve25519.KeyAgreement.PrivateKey, _ peerPublic: String?) -> Data? {
    guard let raw = fromB64u(peerPublic, count: 32),
      let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
      let shared = try? own.sharedSecretFromKeyAgreement(with: peer)
    else { return nil }
    let bytes = shared.withUnsafeBytes { Data($0) }
    return bytes.allSatisfy({ $0 == 0 }) ? nil : bytes
  }

  // MARK: Primitives

  public static func hkdf(_ ikm: Data, salt: Data, info: String, count: Int = 32) -> Data {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: Data(info.utf8), outputByteCount: count
    ).withUnsafeBytes { Data($0) }
  }

  /// 4 zero bytes, then the counter as 8 big-endian bytes.
  static func nonce(_ counter: UInt64) -> Data {
    var data = Data(count: 4)
    withUnsafeBytes(of: counter.bigEndian) { data.append(contentsOf: $0) }
    return data
  }

  /// AES-256-GCM: ciphertext ‖ 16-byte tag (the nonce comes from the counter).
  public static func seal(key: Data, counter: UInt64, _ plaintext: Data) -> Data {
    // A 12-byte nonce and a 32-byte key never make these throw.
    let box = try! AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce(counter)))
    return box.ciphertext + box.tag
  }

  public static func open(key: Data, counter: UInt64, _ sealed: Data) -> Data? {
    guard sealed.count >= tag, let nonce = try? AES.GCM.Nonce(data: nonce(counter)),
      let box = try? AES.GCM.SealedBox(
        nonce: nonce, ciphertext: sealed.prefix(sealed.count - tag), tag: sealed.suffix(tag))
    else { return nil }
    return try? AES.GCM.open(box, using: SymmetricKey(data: key))
  }

  // MARK: Pairing

  /// The key a pairing attempt is sealed with: only someone who scanned (or typed) `code` gets it right.
  public static func pairingKey(_ own: Curve25519.KeyAgreement.PrivateKey, phonePublic: String?, code: String) -> Data?
  {
    sharedSecret(own, phonePublic).map { hkdf($0, salt: Data(code.utf8), info: pairInfo) }
  }

  // MARK: Typed-code PAKE (CPace-style on ristretto255; the phone's half is ios/Wavi/Net/Crypto.swift)

  /// RFC 9380 §5.3.1 with SHA-512.
  static func expandMessageXMD(_ message: Data, dst: Data, count: Int) -> Data {
    let ell = (count + 63) / 64
    let dstPrime = dst + Data([UInt8(dst.count)])
    let msgPrime = Data(count: 128) + message + Data([UInt8(count >> 8), UInt8(count & 0xff), 0]) + dstPrime
    let b0 = Data(SHA512.hash(data: msgPrime))
    var blocks = [Data(SHA512.hash(data: b0 + Data([1]) + dstPrime))]
    var i = 2
    while i <= ell {
      let mixed = Data(zip(b0, blocks[i - 2]).map { $0 ^ $1 })
      blocks.append(Data(SHA512.hash(data: mixed + Data([UInt8(i)]) + dstPrime)))
      i += 1
    }
    return blocks.reduce(Data(), +).prefix(count)
  }

  /// hash_to_ristretto255(code, DST = "wavi pake v1"): @noble's `ristretto255_hasher.hashToCurve`.
  public static func pakeBase(_ code: String) -> Data {
    let uniform = [UInt8](expandMessageXMD(Data(code.utf8), dst: Data(pakeInfo.utf8), count: 64))
    var point = [UInt8](repeating: 0, count: 32)
    _ = crypto_core_ristretto255_from_hash(&point, uniform)
    return Data(point)
  }

  /// scalar · point; nil when the point is not a canonical encoding or the result is the identity.
  static func multiply(_ scalar: Data, _ point: Data) -> Data? {
    let p = [UInt8](point)
    guard p.count == 32, crypto_core_ristretto255_is_valid_point(p) == 1 else { return nil }
    var out = [UInt8](repeating: 0, count: 32)
    guard crypto_scalarmult_ristretto255(&out, [UInt8](scalar), p) == 0 else { return nil }
    return Data(out)
  }

  /// A uniform scalar below the group order (little-endian, 32 bytes).
  static func randomScalar() -> Data {
    var y = [UInt8](repeating: 0, count: 32)
    crypto_core_ristretto255_scalar_random(&y)
    return Data(y)
  }

  /// Wavi's half of a typed-code PAKE: nil when `a` is not a usable group element. `y` (a little-endian scalar) is
  /// fixed only by the test vectors.
  public static func pakeReply(code: String, a: String?, macPublic: String, y: Data? = nil) -> (b: String, box: String)?
  {
    guard let bytesA = fromB64u(a, count: 32) else { return nil }
    let y = y ?? randomScalar()
    // The identity (all zero) and non-canonical encodings fail here, the identity as the product's check.
    guard let shared = multiply(y, bytesA), let bytesB = multiply(y, pakeBase(code)) else { return nil }
    let key = hkdf(shared, salt: bytesA + bytesB, info: pakeInfo)
    let plain = OrderedJSON.object(JSONObject([("key", .string(macPublic))])).stringify()
    return (b64u(bytesB), b64u(seal(key: key, counter: 0, Data(plain.utf8))))
  }

  // MARK: Session

  public static func authProof(secret: Data, serverNonce: Data, clientNonce: Data) -> Data {
    Data(
      HMAC<SHA256>.authenticationCode(
        for: Data(authInfo.utf8) + serverNonce + clientNonce, using: SymmetricKey(data: secret)))
  }

  /// Constant time in the proof's bytes.
  public static func proofMatches(_ expected: Data, _ given: Data?) -> Bool {
    guard let given, given.count == expected.count else { return false }
    return zip(expected, given).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
  }

  public static func sessionKeys(secret: Data, serverNonce: Data, clientNonce: Data) -> (
    fromPhone: Data, toPhone: Data
  ) {
    let material = hkdf(secret, salt: serverNonce + clientNonce, info: sessionInfo, count: 64)
    return (Data(material.prefix(32)), Data(material.suffix(32)))
  }
}

/// One direction of an authenticated connection: frames carry their counter, which must grow, so a recorded frame
/// cannot be played back and two frames never share a nonce.
public struct FrameCipher: Sendable {
  private let sendKey: Data
  private let receiveKey: Data
  private var sent: UInt64 = 0
  /// The last counter received; -1 before the first.
  private var received: Int64 = -1

  public init(sendKey: Data, receiveKey: Data) {
    self.sendKey = sendKey
    self.receiveKey = receiveKey
  }

  /// 8-byte big-endian counter ‖ seal(JSON.stringify(value)).
  public mutating func seal(_ value: OrderedJSON) -> Data {
    let counter = sent
    sent += 1
    var head = Data()
    withUnsafeBytes(of: counter.bigEndian) { head.append(contentsOf: $0) }
    return head + RemoteCrypto.seal(key: sendKey, counter: counter, Data(value.stringify().utf8))
  }

  /// The frame's JSON, or nil when it was tampered with, replayed or not JSON.
  public mutating func open(_ frame: Data) -> OrderedJSON? {
    guard frame.count >= 8 + RemoteCrypto.tag else { return nil }
    let counter = frame.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    // Number.isSafeInteger: at most 2^53 - 1.
    guard counter <= 9_007_199_254_740_991, Int64(counter) > received,
      let plain = RemoteCrypto.open(key: receiveKey, counter: counter, Data(frame.dropFirst(8)))
    else { return nil }
    received = Int64(counter)
    return OrderedJSON.parse(String(decoding: plain, as: UTF8.self))
  }
}
