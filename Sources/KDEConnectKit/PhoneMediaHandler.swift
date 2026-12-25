import Foundation

/// Follows what is playing on the phone.
public actor PhoneMediaHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mpris"]
  public static let sends: Set<String> = ["kdeconnect.mpris.request"]

  private let now: @Sendable () -> Date
  private let onChange: @Sendable (PhonePlayer?) async -> Void
  private var media = PhoneMedia()
  private var send: (@Sendable (Packet) async throws -> Void)?

  public init(now: @escaping @Sendable () -> Date, onChange: @escaping @Sendable (PhonePlayer?) async -> Void) {
    self.now = now
    self.onChange = onChange
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    self.send = send
    try? await send(Packet(type: "kdeconnect.mpris.request", body: ["requestPlayerList": .bool(true)]))
  }

  public func receive(_ packet: Packet) async {
    let old = media.current
    let requests = media.receive(packet, now: now())
    if media.current != old { await onChange(media.current) }
    for request in requests { try? await send?(request) }
  }

  // The manager clears what is shown.
  public func disconnected() {
    media = PhoneMedia()
    send = nil
  }
}
