public enum HandshakeStep: Sendable, CaseIterable { case plainIdentity, tls, secureIdentity }

/// Ways the simulated phone can misbehave.
public struct Faults: Sendable {
  public static let none = Faults()

  /// Accept TCP connections, then close them at once.
  public var refuseConnections = false
  /// When accepting, start TLS straight away instead of waiting for the plain text identity.
  public var joinIdentityWithTLS = false
  /// Send everything a few bytes at a time.
  public var splitPackets = false
  /// Send two pings in the same write as the secure identity.
  public var joinPackets = false
  /// Close a connection that arrives within a second of the previous one, as Android does.
  public var dropRepeatsWithinOneSecond = false
  /// Go silent at this step.
  public var stallAt: HandshakeStep?
  /// Claim a different ID or version once encrypted.
  public var secureIdentityID: String?
  public var secureIdentityVersion: Int?
  /// The version claimed throughout.
  public var protocolVersion: Int?
  /// The packet types it says it accepts, if not the usual ones.
  public var incoming: Set<String>?

  public init() {}
}
