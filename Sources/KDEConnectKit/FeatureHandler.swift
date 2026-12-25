/// What features are made for.
public struct FeatureContext: Sendable {
  public let id: String
  public let name: String
  public let settings: DeviceSettings

  public init(id: String, name: String, settings: DeviceSettings) {
    self.id = id
    self.name = name
    self.settings = settings
  }
}

/// One feature, such as battery or ping, for one paired device.
public protocol FeatureHandler: Actor {
  /// Packet types this feature wants from the device.
  static var receives: Set<String> { get }
  /// Packet types this feature sends to it.
  static var sends: Set<String> { get }
  /// Called when the device connects, and again without `disconnected` if a new connection replaces the old one.
  func connected(send: @escaping @Sendable (Packet) async throws -> Void) async
  func receive(_ packet: Packet) async
  func disconnected() async
}
