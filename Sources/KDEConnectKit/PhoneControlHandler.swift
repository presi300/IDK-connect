/// Lets the device know that we may control it, and hears whether it accepts typing.
public actor PhoneControlHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mousepad.keyboardstate"]
  public static let sends: Set<String> = [PhoneAbility.control.rawValue]

  private let onChange: @Sendable (PhoneControlHandler, Bool) async -> Void

  public init(onChange: @escaping @Sendable (PhoneControlHandler, Bool) async -> Void) { self.onChange = onChange }
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func receive(_ packet: Packet) async { if let state = packet.bool("state") { await onChange(self, state) } }
  public func disconnected() {}
}
