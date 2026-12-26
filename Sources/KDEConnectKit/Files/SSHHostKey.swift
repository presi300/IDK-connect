import Foundation
import Security

/// The device's file server has the same key as its certificate, so we know what to expect.
public enum SSHHostKey {
  /// Stands for the device, whatever its address is.
  static let alias = "device"

  /// A line for a file of known hosts. Throws `wrongKey` for a key that can't be checked.
  public static func line(certificateDER: [UInt8]) throws -> String {
    guard let certificate = SecCertificateCreateWithData(nil, Data(certificateDER) as CFData), let key = SecCertificateCopyKey(certificate),
          let attributes = SecKeyCopyAttributes(key) as? [CFString: Any], let type = attributes[kSecAttrKeyType] as? String, let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
      throw FilesProblem.wrongKey
    }
    let bytes = Array(raw)
    if type == kSecAttrKeyTypeRSA as String {
      // SEQUENCE { modulus INTEGER, exponent INTEGER }, whose numbers look the same in SSH.
      var rest = bytes[...]
      guard let sequence = part(0x30, of: &rest) else { throw FilesProblem.wrongKey }
      rest = sequence
      guard let modulus = part(0x02, of: &rest), let exponent = part(0x02, of: &rest) else { throw FilesProblem.wrongKey }
      return line("ssh-rsa", [Array(exponent), Array(modulus)])
    }
    guard type == kSecAttrKeyTypeECSECPrimeRandom as String, bytes.first == 4, let curve = [65: "nistp256", 97: "nistp384", 133: "nistp521"][bytes.count] else { throw FilesProblem.wrongKey }
    return line("ecdsa-sha2-\(curve)", [Array(curve.utf8), bytes])
  }

  private static func line(_ type: String, _ fields: [[UInt8]]) -> String {
    let blob = ([Array(type.utf8)] + fields).flatMap { field in withUnsafeBytes(of: UInt32(field.count).bigEndian) { Array($0) } + field }
    return "\(alias) \(type) \(Data(blob).base64EncodedString())"
  }

  /// The contents of the next ASN.1 element, if it is of this kind.
  private static func part(_ tag: UInt8, of rest: inout ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
    guard rest.popFirst() == tag, let first = rest.popFirst() else { return nil }
    var length = Int(first)
    if first >= 0x80 {
      guard (1...3).contains(first & 0x7F) else { return nil }
      length = 0
      for _ in 0..<(first & 0x7F) {
        guard let next = rest.popFirst() else { return nil }
        length = length << 8 | Int(next)
      }
    }
    guard rest.count >= length else { return nil }
    defer { rest = rest.dropFirst(length) }
    return rest.prefix(length)
  }
}
