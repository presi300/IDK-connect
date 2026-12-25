import Crypto
import SwiftASN1
import X509

/// The code both screens show while pairing, such as `4F2A 91C7`.
///
/// It covers both public keys and the time of the request, so a device in the middle would show a different one.
public func verificationCode(ownCertificateDER: [UInt8], peerCertificateDER: [UInt8], timestamp: Int64) throws -> String {
  let own = try publicKeyInfo(ofCertificateDER: ownCertificateDER)
  let peer = try publicKeyInfo(ofCertificateDER: peerCertificateDER)
  let ownIsLesser = own.lexicographicallyPrecedes(peer)
  var hash = SHA256()
  hash.update(data: ownIsLesser ? peer : own)
  hash.update(data: ownIsLesser ? own : peer)
  hash.update(data: Array(String(timestamp).utf8))
  let digits = hash.finalize().prefix(4).map { byte in
    let hex = String(byte, radix: 16, uppercase: true)
    return hex.count == 1 ? "0" + hex : hex
  }.joined()
  return "\(digits.prefix(4)) \(digits.suffix(4))"
}

public func commonName(ofCertificateDER der: [UInt8]) throws -> String? {
  for relativeName in try Certificate(derEncoded: der).subject {
    for attribute in relativeName where attribute.type == .RDNAttributeType.commonName {
      return String(attribute.value)
    }
  }
  return nil
}

/// The whole SubjectPublicKeyInfo structure, not just the key inside it.
private func publicKeyInfo(ofCertificateDER der: [UInt8]) throws -> [UInt8] {
  try Certificate(derEncoded: der).publicKey.serializeAsPEM().derBytes
}
