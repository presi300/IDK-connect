import Foundation
import KDEConnectKit
import Synchronization

/// Makes the features for each device. The manager also calls `make` just to learn what they are.
final class Features: Sendable {
  let manager = Mutex<ConnectionManager?>(nil)
  private let trust: any TrustStore
  private let notifier: any UserNotifier
  private let permission: any InputPermission
  private let input: any InputSink
  private let volume: any VolumeControl
  private let keys: any MediaKeys
  private let log: ConnectionLog?
  private let batteryAlerts = Mutex<[String: LowBatteryAlert]>([:])

  init(trust: any TrustStore, notifier: any UserNotifier, permission: any InputPermission, input: any InputSink, volume: any VolumeControl,
       keys: any MediaKeys, log: ConnectionLog? = nil) {
    self.log = log
    self.trust = trust
    self.notifier = notifier
    self.permission = permission
    self.input = input
    self.volume = volume
    self.keys = keys
  }

  /// Made when it is first needed, since `make` is also called for devices that aren't paired.
  private func batteryAlert(for id: String) -> LowBatteryAlert {
    batteryAlerts.withLock { alerts in
      let alert = alerts[id] ?? LowBatteryAlert()
      alerts[id] = alert
      return alert
    }
  }

  /// How many devices have a battery alert to remember.
  var alertCount: Int { batteryAlerts.withLock { $0.count } }

  func make(_ context: FeatureContext) -> [any FeatureHandler] {
    let id = context.id, name = context.name
    var features: [any FeatureHandler] = [
      BatteryHandler(
        deviceName: name, alert: { [weak self] in self?.batteryAlert(for: id) ?? .init() }, alertEnabled: { [trust] in await trust.device(id: id)?.settings.lowBatteryAlert ?? true },
        notifier: notifier, onChange: { [weak self] level in await self?.manager.withLock { $0 }?.updateBattery(level, for: id) }),
      PingHandler(deviceName: name, notifier: notifier),
      PhoneMediaHandler(now: { Date() }, onChange: { [weak self] player in await self?.manager.withLock { $0 }?.updateMedia(player, for: id) }),
    ]
    if context.settings.remoteInput, permission.isGranted { features.append(RemoteInputHandler(sink: input, clock: ContinuousClock(), log: log)) }
    if context.settings.macMedia, permission.isGranted {
      features.append(MacMediaHandler(
        playerName: { [weak self] in await self?.manager.withLock { $0 }?.name ?? "Mac" }, volume: volume, keys: keys, clock: ContinuousClock()))
    }
    return features
  }
}
