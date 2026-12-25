import Foundation
import KDEConnectKit
import Observation

/// What the interface shows. The connection manager owns the devices; this only follows it.
@MainActor @Observable final class AppModel {
  private(set) var snapshot = ManagerSnapshot(devices: [], nextAttempt: nil)
  /// Set when saved pairings were lost, until the user dismisses it.
  private(set) var startupNotice: String?
  var isPanelOpen = false
  var notificationsDenied = false
  /// The device the user chose last.
  var selectedID: String? { didSet { defaults.set(selectedID, forKey: Self.selectionKey) } }

  @ObservationIgnored let manager: ConnectionManager
  @ObservationIgnored private let notifier: any UserNotifier
  @ObservationIgnored private let defaults: UserDefaults
  /// The code last seen from each device that is asking to pair, so that each request is announced once.
  @ObservationIgnored private var seenCodes: [String: String] = [:]
  private static let selectionKey = "selectedDevice"

  init(manager: ConnectionManager, notifier: any UserNotifier, defaults: UserDefaults, recoveredFrom: URL? = nil) {
    self.manager = manager
    self.notifier = notifier
    self.defaults = defaults
    selectedID = defaults.string(forKey: Self.selectionKey)
    if recoveredFrom != nil {
      startupNotice = "Your paired devices couldn't be read, so you'll need to pair again. A copy of the old file was kept."
    }
  }

  var pairedDevices: [DeviceSnapshot] { snapshot.devices.filter { $0.pairing == .paired } }
  var newDevices: [DeviceSnapshot] { snapshot.devices.filter { $0.pairing != .paired } }

  var incomingRequest: DeviceSnapshot? { snapshot.devices.first { $0.requestedCode != nil } }

  /// The device the panel is about. A request to pair can't wait, so it comes first.
  var selected: DeviceSnapshot? {
    incomingRequest ?? pairedDevices.first { $0.id == selectedID } ?? pairedDevices.first
  }

  /// Without notifications, the menu bar icon is the only way to say that a phone is asking to pair.
  var needsBadge: Bool { notificationsDenied && incomingRequest != nil }

  func dismissStartupNotice() { startupNotice = nil }

  /// Keeps up with the manager until cancelled.
  func follow() async {
    for await snapshot in await manager.snapshots { show(snapshot) }
  }

  /// Returns the task that tells the user about a new request, if there is one.
  @discardableResult
  func show(_ snapshot: ManagerSnapshot) -> Task<Void, Never>? {
    self.snapshot = snapshot
    let asking = snapshot.devices.filter { device in device.requestedCode.map { $0 != seenCodes[device.id] } ?? false }
    seenCodes = Dictionary(snapshot.devices.compactMap { device in device.requestedCode.map { (device.id, $0) } }) { $1 }
    guard !asking.isEmpty, !isPanelOpen else { return nil }
    return Task { [notifier] in
      for device in asking {
        await notifier.notify(
          title: "\(device.name) wants to pair", body: "Open IDK Connect and check that both devices show the same code.",
          id: LocalNotifier.pairingPrefix + device.id)
      }
    }
  }
}

extension DeviceSnapshot {
  /// The code to compare when the device is asking to pair.
  var requestedCode: String? { if case .requestedByPeer(let code) = pairing { code } else { nil } }
}
