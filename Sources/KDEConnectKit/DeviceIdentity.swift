import Crypto
import Foundation
import SwiftASN1
import X509

public enum DeviceType: String, Sendable, Codable {
  case desktop, laptop, phone, tablet, tv, unknown

  public init(protocolName: String) {
    self = protocolName == "smartphone" ? .phone : DeviceType(rawValue: protocolName) ?? .unknown
  }
}

public enum DeviceRules {
  public static let protocolVersion = 8
  public static let nameLimit = 32
  /// One visible character can be made of any number of parts, so bytes are limited too.
  static let nameByteLimit = 1024

  public static func isValidID(_ id: String) -> Bool {
    (32...38).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
      switch byte {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
           UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"): true
      default: false
      }
    }
  }

  /// The name without the characters the protocol forbids or that can't be seen, or nil if nothing is left to see.
  public static func cleanName(_ name: String) -> String? {
    let forbidden: Set<Unicode.Scalar> = ["\"", "'", ",", ";", ":", ".", "!", "?", "(", ")", "[", "]", "<", ">"]
    var allowed = String.UnicodeScalarView()
    for scalar in String(name.map { $0.isNewline ? " " : $0 }).unicodeScalars {
      let kind = scalar.properties.generalCategory
      // The joiner is invisible too, but it holds emoji such as families together.
      let isHidden = kind == .control || (kind == .format && scalar != "\u{200D}")
      if !forbidden.contains(scalar), !isHidden { allowed.append(scalar) }
    }
    var cleaned = "", bytes = 0
    for character in String(allowed).trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit) {
      bytes += character.utf8.count
      guard bytes <= nameByteLimit else { break }
      cleaned.append(character)
    }
    cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.unicodeScalars.contains(where: isVisible) ? cleaned : nil
  }

  private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
    guard !scalar.properties.isDefaultIgnorableCodePoint, !scalar.properties.isWhitespace else { return false }
    return switch scalar.properties.generalCategory {
    case .nonspacingMark, .enclosingMark, .unassigned: false
    default: true
    }
  }
}

public struct Capabilities: Sendable, Equatable {
  public var incoming: Set<String>
  public var outgoing: Set<String>

  public init(incoming: Set<String> = [], outgoing: Set<String> = []) {
    self.incoming = incoming
    self.outgoing = outgoing
  }
}

/// Who this device is: its ID, its name, and the certificate that proves it.
public struct DeviceIdentity: Sendable, Equatable {
  public let id: String
  public var name: String
  public let type: DeviceType
  public let certificateDER: [UInt8]
  public let privateKeyPEM: String

  public init(id: String, name: String, type: DeviceType, certificateDER: [UInt8], privateKeyPEM: String) {
    self.id = id
    self.name = DeviceRules.cleanName(name) ?? "Mac"
    self.type = type
    self.certificateDER = certificateDER
    self.privateKeyPEM = privateKeyPEM
  }

  public static func generate(name: String, type: DeviceType, now: Date) throws -> DeviceIdentity {
    let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "_")
    let key = P384.Signing.PrivateKey()
    let subject = try DistinguishedName {
      CommonName(id)
      OrganizationName("KDE")
      OrganizationalUnitName("KDE Connect")
    }
    let day: TimeInterval = 86_400
    let certificate = try Certificate(
      version: .v3, serialNumber: .init(), publicKey: .init(key.publicKey),
      notValidBefore: now.addingTimeInterval(-365 * day), notValidAfter: now.addingTimeInterval(3650 * day),
      issuer: subject, subject: subject, signatureAlgorithm: .ecdsaWithSHA384, extensions: .init(),
      issuerPrivateKey: .init(key))
    return DeviceIdentity(
      id: id, name: name, type: type, certificateDER: try certificate.serializeAsPEM().derBytes,
      privateKeyPEM: key.pemRepresentation)
  }

  /// Sent over UDP to say where we listen.
  public func discoveryPacket(tcpPort: Int) -> Packet {
    packet(adding: ["tcpPort": .int(Int64(tcpPort))])
  }

  /// Sent in plain text when we open a connection.
  public func connectionPacket(targetID: String, targetVersion: Int) -> Packet {
    packet(adding: ["targetDeviceId": .string(targetID), "targetProtocolVersion": .int(Int64(targetVersion))])
  }

  /// Sent by both sides once the connection is encrypted.
  public func identityPacket(capabilities: Capabilities) -> Packet {
    packet(adding: [
      "deviceType": .string(type.rawValue),
      "incomingCapabilities": .array(capabilities.incoming.sorted().map(JSONValue.string)),
      "outgoingCapabilities": .array(capabilities.outgoing.sorted().map(JSONValue.string)),
    ])
  }

  private func packet(adding extra: [String: JSONValue]) -> Packet {
    let common: [String: JSONValue] = [
      "deviceId": .string(id), "deviceName": .string(name), "protocolVersion": .int(Int64(DeviceRules.protocolVersion)),
    ]
    return Packet(type: "kdeconnect.identity", body: common.merging(extra) { $1 })
  }
}
