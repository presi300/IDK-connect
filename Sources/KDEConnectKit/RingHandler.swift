/// Lets the device make this Mac ring, to find it.
public actor RingHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.findmyphone.request"]
  public static let sends: Set<String> = []

  private let onRequest: @Sendable () async -> Void

  public init(onRequest: @escaping @Sendable () async -> Void) { self.onRequest = onRequest }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func receive(_ packet: Packet) async { await onRequest() }
  public func disconnected() {}
}
