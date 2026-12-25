import Foundation

/// Shows a notification on this Mac.
public protocol UserNotifier: Sendable {
  func notify(title: String, body: String, id: String) async
}

public actor PingHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.ping"]
  public static let sends: Set<String> = ["kdeconnect.ping"]

  private let deviceName: String
  private let notifier: any UserNotifier

  public init(deviceName: String, notifier: any UserNotifier) {
    self.deviceName = deviceName
    self.notifier = notifier
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func disconnected() {}

  public func receive(_ packet: Packet) async {
    let message = packet.string("message")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    await notifier.notify(title: deviceName, body: message.isEmpty ? "Ping!" : message, id: UUID().uuidString)
  }
}
