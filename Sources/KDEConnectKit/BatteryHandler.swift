import Foundation
import Synchronization

/// Remembers whether the user has been told about a low battery. One per device, kept across connections, so that
/// reconnecting doesn't repeat the alert.
public final class LowBatteryAlert: Sendable {
  fileprivate let hasAlerted = Mutex(false)
  public init() {}
}

public actor BatteryHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.battery"]
  public static let sends: Set<String> = []

  private static let low = 20
  private static let recovered = 25

  private let deviceName: String
  private let alert: @Sendable () -> LowBatteryAlert
  private let alertEnabled: @Sendable () async -> Bool
  private let notifier: any UserNotifier
  private let onChange: @Sendable (BatteryLevel?) async -> Void

  public init(deviceName: String, alert: @escaping @Sendable () -> LowBatteryAlert, alertEnabled: @escaping @Sendable () async -> Bool,
              notifier: any UserNotifier, onChange: @escaping @Sendable (BatteryLevel?) async -> Void) {
    self.deviceName = deviceName
    self.alert = alert
    self.alertEnabled = alertEnabled
    self.notifier = notifier
    self.onChange = onChange
  }

  // The device reports its battery by itself on connecting, and the manager clears it on disconnecting.
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func disconnected() {}

  public func receive(_ packet: Packet) async {
    guard let charge = packet.int("currentCharge") else { return }
    guard charge >= 0 else { return await onChange(nil) }
    let level = BatteryLevel(percent: Int(min(charge, 100)), charging: packet.bool("isCharging") ?? false)
    await onChange(level)
    await alertIfNeeded(level)
  }

  private func alertIfNeeded(_ level: BatteryLevel) async {
    let alert = alert()
    if level.charging || level.percent >= Self.recovered { alert.hasAlerted.withLock { $0 = false } }
    guard !level.charging, level.percent < Self.low, await alertEnabled() else { return }
    let isNews = alert.hasAlerted.withLock { hasAlerted in
      defer { hasAlerted = true }
      return !hasAlerted
    }
    guard isNews else { return }
    await notifier.notify(title: "\(deviceName) battery is low", body: "\(level.percent)% remaining", id: UUID().uuidString)
  }
}
