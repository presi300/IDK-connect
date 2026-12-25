public enum HandshakeError: Error, Equatable {
  case timedOut, invalidIdentity, wrongTarget, unsupportedVersion(Int), versionDowngrade
  case identityChanged, certificateMismatch, peerClosed, notWelcome
}

/// What another device says about itself, with the certificate it proved it holds.
public struct PeerInfo: Sendable, Equatable {
  public let id: String
  public let name: String
  public let type: DeviceType
  public let protocolVersion: Int
  public let capabilities: Capabilities
  public let certificateDER: [UInt8]

  public init(identity: Packet, certificateDER: [UInt8]) throws {
    guard identity.type == "kdeconnect.identity",
          let id = identity.string("deviceId"), DeviceRules.isValidID(id),
          let version = identity.int("protocolVersion").flatMap({ Int(exactly: $0) })
    else { throw HandshakeError.invalidIdentity }
    self.id = id
    self.name = identity.string("deviceName").flatMap(DeviceRules.cleanName) ?? "Unnamed device"
    self.type = DeviceType(protocolName: identity.string("deviceType") ?? "")
    self.protocolVersion = version
    self.capabilities = Capabilities(
      incoming: Set(identity.strings("incomingCapabilities") ?? []),
      outgoing: Set(identity.strings("outgoingCapabilities") ?? []))
    self.certificateDER = certificateDER
  }
}
