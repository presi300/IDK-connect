import Foundation
import KDEConnectKit
import Observation

/// What the interface shows. The connection manager owns the devices; this only follows it.
@MainActor @Observable final class AppModel {
  private(set) var snapshot = ManagerSnapshot(devices: [], nextAttempt: nil)
  /// Set when saved pairings were lost, until the user dismisses it.
  private(set) var startupNotice: String?
  var isPanelOpen = false {
    didSet {
      if !isPanelOpen {
        isAddingDevice = false
        pingResult = nil
      }
      updateSearch()
    }
  }
  /// Whether the user opened Add device.
  var isAddingDevice = false { didSet { updateSearch() } }
  private(set) var hasSeenWelcome: Bool
  private(set) var macName: String
  private(set) var savedAddresses: [String]
  var isVisible: Bool {
    didSet {
      defaults.set(!isVisible, forKey: Self.hiddenKey)
      Task { [manager, isVisible] in await manager.setVisibleToNewDevices(isVisible) }
    }
  }
  /// What came of the last ping, shown briefly.
  private(set) var pingResult: String?
  /// Whether macOS shows our notifications.
  var notificationsAllowed = true
  /// Whether macOS lets us post input.
  private(set) var isInputAllowed: Bool
  /// The device the user chose last.
  var selectedID: String? { didSet { defaults.set(selectedID, forKey: Self.selectionKey) } }

  /// The device whose code is shown. It stays until that pairing ends, so that no other device can take its place
  /// just as the user presses Pair.
  private var pairingID: String?
  private var possibleReplacement: (oldID: String, newID: String)?

  @ObservationIgnored let manager: ConnectionManager
  @ObservationIgnored var onWelcomeFinished: () -> Void = {}
  @ObservationIgnored var openSettings: () -> Void = {}
  @ObservationIgnored let log: ConnectionLog
  @ObservationIgnored private var lastCommand: Task<Void, Never>?
  @ObservationIgnored private let permission: any InputPermission
  @ObservationIgnored private let identityStore: IdentityStore?
  @ObservationIgnored private var search: (isOn: Bool, task: Task<Void, Never>?) = (false, nil)
  @ObservationIgnored private let notifier: any UserNotifier
  @ObservationIgnored private let defaults: UserDefaults
  /// The code last seen from each device that is asking to pair, so that each request is announced once.
  @ObservationIgnored private var seenCodes: [String: String] = [:]
  private static let selectionKey = "selectedDevice"
  private static let welcomeKey = "hasSeenWelcome"
  private static let addressesKey = "savedAddresses"
  private static let noticeKey = "pairingsWereLost"
  private static let hiddenKey = "hiddenFromNewDevices"

  init(manager: ConnectionManager, notifier: any UserNotifier, defaults: UserDefaults, recoveredFrom: URL? = nil,
       macName: String = "", identityStore: IdentityStore? = nil, log: ConnectionLog = ConnectionLog(),
       permission: any InputPermission = AccessibilityPermission()) {
    self.manager = manager
    self.notifier = notifier
    self.defaults = defaults
    self.macName = macName
    self.identityStore = identityStore
    self.log = log
    self.permission = permission
    isInputAllowed = permission.isGranted
    selectedID = defaults.string(forKey: Self.selectionKey)
    hasSeenWelcome = defaults.bool(forKey: Self.welcomeKey)
    savedAddresses = defaults.stringArray(forKey: Self.addressesKey) ?? []
    isVisible = !defaults.bool(forKey: Self.hiddenKey)
    // The damaged file is moved away at once, so a later launch wouldn't know about it.
    if recoveredFrom != nil { defaults.set(true, forKey: Self.noticeKey) }
    if defaults.bool(forKey: Self.noticeKey) {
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

  // MARK: Which screen

  enum Screen: Equatable { case welcome, addDevice, pairing(DeviceSnapshot), device(DeviceSnapshot) }

  var screen: Screen {
    if !hasSeenWelcome { return .welcome }
    if let device = pairingDevice { return .pairing(device) }
    if !isAddingDevice, let selected { return .device(selected) }
    return .addDevice
  }

  private var pairingDevice: DeviceSnapshot? { snapshot.devices.first { $0.id == pairingID && $0.isPairing } }

  /// Whether to look for devices that aren't paired yet. Not while the panel is closed, except to finish pairing.
  var wantsNewDevices: Bool {
    hasSeenWelcome && (pairingDevice != nil || (isPanelOpen && screen == .addDevice))
  }

  private func updateSearch() {
    let isOn = wantsNewDevices
    guard isOn != search.isOn else { return }
    // One after the other, so that the last one wins.
    search = (isOn, Task { [manager, previous = search.task] in
      await previous?.value
      await manager.setAddingDevice(isOn)
    })
  }

  func finishWelcome() {
    hasSeenWelcome = true
    defaults.set(true, forKey: Self.welcomeKey)
    updateSearch()
    onWelcomeFinished()
  }

  // MARK: What the user does

  func tryNow() { Task { await manager.handle(.userTriedNow) } }

  func requestPairing(_ device: DeviceSnapshot) {
    Task { await manager.requestPairing(device.id) }
  }

  func accept(_ device: DeviceSnapshot) {
    guard let code = device.requestedCode else { return }
    Task { await manager.acceptPairing(device.id, code: code) }
  }

  /// A device that was just paired, and the missing one it may be after a reinstall.
  var replacement: (old: DeviceSnapshot, new: DeviceSnapshot)? {
    guard let possibleReplacement, let old = pairedDevices.first(where: { $0.id == possibleReplacement.oldID }), old.connection != .connected,
          let new = pairedDevices.first(where: { $0.id == possibleReplacement.newID }) else { return nil }
    return (old, new)
  }

  func answerReplacement(isSame: Bool) {
    if isSame, let replacement { Task { await manager.replace(replacement.old.id, with: replacement.new.id) } }
    possibleReplacement = nil
  }

  func cancelPairing(_ device: DeviceSnapshot) { Task { await manager.cancelPairing(device.id) } }
  func unpair(_ device: DeviceSnapshot) { Task { await manager.unpair(device.id) } }

  func setLowBatteryAlert(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.lowBatteryAlert = isOn } }
  }

  // MARK: Control of this Mac

  func setRemoteInput(_ isOn: Bool, for device: DeviceSnapshot) {
    change(device, isTurningOn: isOn) {
      $0.remoteInput = isOn
      $0.hasSeenRemoteOffer = true
    }
  }

  func setMacMedia(_ isOn: Bool, for device: DeviceSnapshot) {
    change(device, isTurningOn: isOn) { $0.macMedia = isOn }
  }

  private func change(_ device: DeviceSnapshot, isTurningOn: Bool, _ change: @escaping @Sendable (inout DeviceSettings) -> Void) {
    if isTurningOn, !permission.isGranted { permission.request() }
    Task {
      await checkPermission()
      await manager.changeSettings(for: device.id, change)
    }
  }

  /// Whether anything is switched on that needs the permission.
  var usesInput: Bool { pairedDevices.contains(where: \.usesInput) }

  /// Something is switched on that macOS doesn't allow.
  var permissionIsMissing: Bool { usesInput && !isInputAllowed }

  /// The device to ask about remote input, once.
  var offer: DeviceSnapshot? {
    guard replacement == nil, let device = selected, device.pairing == .paired, device.connection == .connected,
          !device.settings.hasSeenRemoteOffer, !device.settings.remoteInput else { return nil }
    return device
  }

  func answerOffer(accepts: Bool) {
    guard let offer else { return }
    setRemoteInput(accepts, for: offer)
  }

  /// Finds out whether the permission was given or taken away. macOS doesn't tell.
  func checkPermission() async {
    guard permission.isGranted != isInputAllowed else { return }
    isInputAllowed.toggle()
    await manager.refreshFeatures()
  }

  /// Commands go out in the order they were given, or the last position of a slider might not win.
  func control(_ command: MediaCommand, _ player: String, on device: DeviceSnapshot) {
    lastCommand = Task { [lastCommand, manager] in
      await lastCommand?.value
      try? await manager.send(command.packet(for: player), to: device.id)
    }
  }

  func ping(_ device: DeviceSnapshot) {
    Task {
      do {
        try await manager.send(Packet(type: "kdeconnect.ping"), to: device.id)
        pingResult = "Ping sent"
      } catch {
        pingResult = "The ping couldn't be sent"
      }
      try? await Task.sleep(for: .seconds(3))
      pingResult = nil
    }
  }

  /// Returns whether it is an address.
  func addAddress(_ text: String) async -> Bool {
    guard let address = validAddress(text) else { return false }
    if !savedAddresses.contains(address) { savedAddresses.append(address) }
    defaults.set(savedAddresses, forKey: Self.addressesKey)
    try? await manager.addAddress(address)
    return true
  }

  func removeAddress(_ address: String) async {
    savedAddresses.removeAll { $0 == address }
    defaults.set(savedAddresses, forKey: Self.addressesKey)
    await manager.removeAddress(address)
  }

  /// Returns whether the name could be used.
  func rename(to name: String) async -> Bool {
    guard let name = DeviceRules.cleanName(name), let identity = try? identityStore?.rename(to: name) else { return false }
    macName = identity.name
    await manager.updateIdentity(identity)
    return true
  }

  /// Gives the manager what was saved. Call before starting it.
  func restoreSettings() async {
    await manager.setVisibleToNewDevices(isVisible)
    for address in savedAddresses { try? await manager.addAddress(address) }
  }

  /// A notification is easily missed, so the menu bar icon also says that a phone is asking to pair.
  var needsBadge: Bool { !isPanelOpen && incomingRequest != nil }

  func dismissStartupNotice() {
    startupNotice = nil
    defaults.removeObject(forKey: Self.noticeKey)
  }

  /// Keeps up with the manager until cancelled.
  func follow() async {
    for await snapshot in await manager.snapshots { show(snapshot) }
  }

  /// Returns the task that tells the user about a new request, if there is one.
  @discardableResult
  func show(_ snapshot: ManagerSnapshot) -> Task<Void, Never>? {
    let unpaired = Dictionary(newDevices.map { ($0.id, $0) }) { $1 }
    self.snapshot = snapshot
    if let new = pairedDevices.first(where: { unpaired[$0.id] != nil }) {
      if let oldID = unpaired[new.id]?.likelyReinstallOf { possibleReplacement = (oldID, new.id) }
      selectedID = new.id
      isAddingDevice = false
    }
    if pairingDevice == nil { pairingID = snapshot.devices.first { $0.isPairing }?.id }
    updateSearch()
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
  /// Whether anything is switched on that needs the Accessibility permission.
  var usesInput: Bool { settings.remoteInput || settings.macMedia }

  var isPairing: Bool {
    switch pairing {
    case .requested, .requestedByPeer: true
    case .unpaired, .paired: false
    }
  }

  /// The code to compare when the device is asking to pair.
  var requestedCode: String? { if case .requestedByPeer(let code) = pairing { code } else { nil } }
}
