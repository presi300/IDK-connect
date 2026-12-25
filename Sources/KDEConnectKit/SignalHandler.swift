/// How well one of a phone's SIMs is connected.
public struct MobileSignal: Sendable, Equatable {
  /// 0 to 4.
  public var level: Int
  /// Such as "5G". nil if the phone doesn't know.
  public var network: String?
  public var carrier: String?

  public init(level: Int, network: String? = nil, carrier: String? = nil) {
    self.level = level
    self.network = network
    self.carrier = carrier
  }
}

public actor SignalHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.connectivity_report"]
  public static let sends: Set<String> = []
  private static let longestNetwork = 10, longestCarrier = 40

  private let onChange: @Sendable ([MobileSignal]) async -> Void

  public init(onChange: @escaping @Sendable ([MobileSignal]) async -> Void) { self.onChange = onChange }

  // The phone reports by itself on connecting, and the manager clears it on disconnecting.
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func disconnected() {}

  public func receive(_ packet: Packet) async {
    guard case .object(let sims)? = packet.body["signalStrengths"] else { return }
    let signals = sims.compactMap { id, value -> (order: (Int64, Int64), signal: MobileSignal)? in
      guard case .object(let fields) = value, case .int(let level)? = fields["signalStrength"] else { return nil }
      let slot: Int64 = if case .int(let slot)? = fields["slot"] { slot } else { -1 }
      let network = Self.text(fields["networkType"], Self.longestNetwork)
      return ((slot, Int64(id) ?? .max), MobileSignal(level: Int(max(0, min(level, 4))), network: network == "Unknown" ? nil : network, carrier: Self.text(fields["name"], Self.longestCarrier)))
    }
    await onChange(signals.sorted { $0.order < $1.order }.map(\.signal))
  }

  /// nil for something that can't be a name.
  private static func text(_ value: JSONValue?, _ longest: Int) -> String? {
    guard case .string(let text)? = value, !text.isEmpty, text.count <= longest,
          !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || turnsText($0) }) else { return nil }
    return text
  }
}
