import Foundation
import KDEConnectKit
import Synchronization

/// Makes the features for each device. The manager also calls `make` just to learn what they are.
final class Features: Sendable {
  let manager = Mutex<ConnectionManager?>(nil)
  /// Set before the manager starts.
  let sharing = Mutex<(transfers: Transfers, receiver: any ShareReceiver)?>(nil)
  /// Makes this Mac ring for the phone with this name. Set before the manager starts.
  let ring = Mutex<(@Sendable (String) async -> Void)?>(nil)
  struct Commands: Sendable {
    let runner: any CommandRunner
    let openList: @Sendable () async -> Void
  }
  let commandList = CommandList()
  let fileDoors = FileDoors()
  /// Takes what the devices tell about text messages. Set before the manager starts.
  let messages = Mutex<(@Sendable (_ id: String, _ event: MessagesEvent, _ from: MessagesHandler) async -> Void)?>(nil)
  /// Without it, phones can't run anything. Set before the manager starts.
  let commands = Mutex<Commands?>(nil)
  private let trust: any TrustStore
  private let notifier: any UserNotifier
  private let presenter: any NotificationPresenter
  private let icons: IconStore
  private let clipboard: ClipboardMonitor
  private let permission: any InputPermission
  private let input: any InputSink
  private let slides: any SlidePointer
  private let volume: any VolumeControl & SoundOutputs
  private let keys: any MediaKeys
  private let nowPlaying: any NowPlayingSource
  private let power: any PowerSource
  private let calls: any CallPresenter
  private let callObserver: CallWishes
  private let lowMacBatteries = Mutex<[String: LowMacBattery]>([:])
  private let log: ConnectionLog?
  private let batteryAlerts = Mutex<[String: LowBatteryAlert]>([:])

  init(trust: any TrustStore, notifier: any UserNotifier, presenter: any NotificationPresenter, icons: IconStore, clipboard: ClipboardMonitor, permission: any InputPermission,
       input: any InputSink, slides: any SlidePointer, volume: any VolumeControl & SoundOutputs, keys: any MediaKeys, nowPlaying: any NowPlayingSource, power: any PowerSource,
       calls: any CallPresenter, muter: (any CallObserver)? = nil, pauser: (any CallObserver)? = nil, log: ConnectionLog? = nil) {
    self.calls = calls
    callObserver = CallWishes(trust: trust, muter: muter, pauser: pauser)
    self.nowPlaying = nowPlaying
    self.power = power
    self.log = log
    self.trust = trust
    self.notifier = notifier
    self.presenter = presenter
    self.icons = icons
    self.clipboard = clipboard
    self.permission = permission
    self.input = input
    self.slides = slides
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

  private func lowMacBattery(for id: String) -> LowMacBattery {
    lowMacBatteries.withLock { memories in
      let memory = memories[id] ?? LowMacBattery()
      memories[id] = memory
      return memory
    }
  }

  /// How many devices have a battery alert to remember.
  var alertCount: Int { batteryAlerts.withLock { $0.count } }

  @Sendable private func wantsNotifications(from id: String) async -> Bool { await manager.withLock { $0 }?.wantsNotifications(from: id) ?? false }

  /// Takes away what the device has left on this Mac.
  @Sendable func forgetNotifications(from id: String) async {
    await presenter.remove(await presenter.shown(from: id), from: id)
    icons.removeAll(for: id)
  }

  func make(_ context: FeatureContext) -> [any FeatureHandler] {
    let id = context.id, name = context.name
    var features: [any FeatureHandler] = [
      BatteryHandler(
        deviceName: name, alert: { [weak self] in self?.batteryAlert(for: id) ?? .init() }, alertEnabled: { [trust] in await trust.device(id: id)?.settings.lowBatteryAlert ?? true },
        notifier: notifier, onChange: { [weak self] level in await self?.manager.withLock { $0 }?.updateBattery(level, for: id) }),
      SignalHandler(onChange: { [weak self] in await self?.manager.withLock { $0 }?.updateSignals($0, for: id) }),
      PingHandler(deviceName: name, notifier: notifier),
      PhoneMediaHandler(now: { Date() }, onChange: { [weak self] player in await self?.manager.withLock { $0 }?.updateMedia(player, for: id) }),
      FindPhoneHandler(),
      PhoneControlHandler(onChange: { [weak self] in await self?.manager.withLock { $0 }?.updateTyping($1, for: id, from: $0) }),
    ]
    if context.settings.ringsMac { features.append(RingHandler { [weak self] in await self?.ring.withLock { $0 }?(name) }) }
    if context.settings.runsCommands, let commands = commands.withLock({ $0 }) {
      features.append(RunCommandHandler(list: commandList, runner: commands.runner, openList: commands.openList, log: log))
    }
    // Only then the device is ever asked to share its storage.
    if context.settings.showsFiles {
      features.append(FilesHandler(onConnect: { [fileDoors] in fileDoors.set($0, for: id) }, onStop: { [fileDoors] in await fileDoors.stopped(id) }))
    }
    // Only then the device is ever asked for its messages and contacts.
    if context.settings.readsMessages {
      features.append(MessagesHandler(
        wantsContacts: { [weak self] in await self?.manager.withLock { $0 }?.can(.contacts, id) ?? false },
        fetch: { [weak self] packet in
          guard let manager = self?.manager.withLock({ $0 }) else { throw ManagerError.notConnected }
          return try await manager.fetchPayload(of: packet, from: id, limit: 25_000_000)
        },
        decline: { [weak self] in await self?.manager.withLock { $0 }?.declinePayload(of: $0, from: id) }, log: log,
        onEvent: { [weak self] in await self?.messages.withLock { $0 }?(id, $0, $1) }))
    }
    if context.settings.showsMacBattery, power.battery() != nil {
      features.append(MacBatteryHandler(power: power, memory: { [weak self] in self?.lowMacBattery(for: id) ?? .init() }))
    }
    if context.settings.callAlerts {
      features.append(CallHandler(deviceID: id, alerts: .init(
        name: name, presenter: calls, canSilence: { [weak self] in await self?.manager.withLock { $0 }?.can(.silenceRinger, id) ?? false },
        showsNotifications: { [weak self] in await self?.wantsNotifications(from: id) ?? true },
        onChange: { [weak self] in await self?.manager.withLock { $0 }?.updateCall($1, for: id, from: $0) }), observer: callObserver, log: log))
    } else if context.settings.muteDuringCalls || context.settings.pauseDuringCalls {
      features.append(QuietCallHandler(deviceID: id, observer: callObserver, log: log))
    }
    // Both say that text may come from this Mac, because the button works either way.
    features.append(context.settings.clipboard ? ClipboardHandler(monitor: clipboard) : ClipboardButtonHandler())
    if let (transfers, receiver) = sharing.withLock({ $0 }) {
      features.append(context.settings.files
        ? ShareHandler(deviceID: id, transfers: transfers, receiver: receiver) : ShareSendingHandler(deviceID: id, transfers: transfers))
    }
    if context.settings.notifications {
      features.append(NotificationHandler(
        deviceID: id, presenter: WantedOnly(presenter: presenter, isWanted: wantsNotifications), icons: icons, clock: ContinuousClock(), now: { Date() },
        fetch: { [weak self] packet in
          guard let manager = self?.manager.withLock({ $0 }) else { throw ManagerError.notConnected }
          let icon = try await manager.fetchPayload(of: packet, from: id, limit: 1_048_576)
          // It must not be saved after everything from this device was removed.
          guard await manager.wantsNotifications(from: id) else { throw ManagerError.notConnected }
          return icon
        },
        decline: { [weak self] in await self?.manager.withLock { $0 }?.declinePayload(of: $0, from: id) },
        onChange: { [weak self] in await self?.manager.withLock { $0 }?.updateNotifications($1, for: id, from: $0) }))
    }
    if context.settings.remoteInput, permission.isGranted { features.append(RemoteInputHandler(sink: input, slides: slides, clock: ContinuousClock(), log: log)) }
    // Unlike the media keys, this needs no permission.
    if context.settings.macMedia { features.append(SoundOutputHandler(outputs: volume, clock: ContinuousClock())) }
    if context.settings.macMedia, permission.isGranted {
      features.append(MacMediaHandler(
        playerName: { [weak self] in await self?.manager.withLock { $0 }?.name ?? "Mac" }, volume: volume, keys: keys, nowPlaying: nowPlaying,
        sendCover: { [weak self] in try await self?.sharing.withLock { $0 }?.0.send($0, with: $1, to: id) }, clock: ContinuousClock()))
    }
    return features
  }
}

/// What the user wants to happen during calls. It can be changed without a new connection.
private struct CallWishes: CallObserver {
  let trust: any TrustStore
  let muter, pauser: (any CallObserver)?

  func callStarted(on id: String) async {
    guard let settings = await trust.device(id: id)?.settings else { return }
    if settings.muteDuringCalls { await muter?.callStarted(on: id) }
    if settings.pauseDuringCalls { await pauser?.callStarted(on: id) }
  }
  func callEnded(on id: String) async {
    // First, or the beginning would be lost.
    await muter?.callEnded(on: id)
    await pauser?.callEnded(on: id)
  }
  func phoneLost(_ id: String) async {
    await muter?.phoneLost(id)
    await pauser?.phoneLost(id)
  }
}

/// Shows nothing for a device that was just unpaired or switched off, even if it was already on its way.
private struct WantedOnly: NotificationPresenter {
  let presenter: any NotificationPresenter
  let isWanted: @Sendable (String) async -> Bool

  func show(_ notification: PhoneNotification, from device: String) async {
    if await isWanted(device) { await presenter.show(notification, from: device) }
  }
  func remove(_ ids: [String], from device: String) async { await presenter.remove(ids, from: device) }
  func shown(from device: String) async -> [String] { await presenter.shown(from: device) }
}
