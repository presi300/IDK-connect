import AppKit
import Foundation
@testable import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

final class ChangingPermission: InputPermission {
  private let state = Mutex((isGranted: false, requests: 0))
  var isGranted: Bool {
    get { state.withLock { $0.isGranted } }
    set { state.withLock { $0.isGranted = newValue } }
  }
  var requests: Int { state.withLock { $0.requests } }
  func request() { state.withLock { $0.requests += 1 } }
}

struct NoInput: InputSink {
  let isAllowed = true
  func surface() -> InputSurface { InputSurface(pointer: .zero, displays: []) }
  func post(_ events: [InputEvent]) {}
  func discardTyping() {}
}

struct NoMedia: VolumeControl, SoundOutputs, MediaKeys, NowPlayingSource {
  func updates() -> AsyncStream<MacPlayer?> { AsyncStream { $0.yield(nil) } }
  func outputs() async -> [SoundOutput] { [SoundOutput(id: "in", name: "Speakers", volume: 40, isMuted: false, isDefault: true)] }
  func setVolume(_ volume: Int, of id: String) async {}
  func setMuted(_ isMuted: Bool, _ id: String) async {}
  func choose(_ id: String) async {}
  func level() async -> Int? { nil }
  func set(_ level: Int) async {}
  func press(_ key: MediaKey) async {}
  var changes: AsyncStream<Void> { AsyncStream { _ in } }
}

/// Remembers what the Mac would show.
final class RecordingBanners: AppNotifier, NotificationPresenter, CallPresenter {
  private let callState = Mutex((ringing: [String](), all: [String](), ended: [String]()))
  /// Banners about calls that are on the Mac now, all there have been, and those about unanswered ones.
  var ringing: [String] { callState.withLock { $0.ringing } }
  var allCalls: [String] { callState.withLock { $0.all } }
  var endedCalls: [String] { callState.withLock { $0.ended } }
  func showCall(from caller: String?, on device: String, named name: String, canSilence: Bool) async {
    let text = "\(caller ?? "nobody known") on \(name)\(canSilence ? ", can be silenced" : "")"
    callState.withLock { ($0.ringing, $0.all) = ([text], $0.all + [text]) }
  }
  func removeCall(on device: String) async { callState.withLock { $0.ringing = [] } }
  func callEnded(from caller: String?, on device: String, named name: String) async { callState.withLock { $0.ended.append(caller ?? "nobody known") } }
  private let targets = Mutex<[BannerTarget?]>([])
  /// What clicking each notice does.
  var noticeTargets: [BannerTarget?] { targets.withLock { $0 } }
  func notify(title: String, body: String, id: String, target: BannerTarget?) async {
    targets.withLock { $0.append(target) }
    await notify(title: title, body: body, id: id)
  }
  private let state = Mutex((notices: [String](), shown: [String](), removed: [String]()))
  var notices: [String] { state.withLock { $0.notices } }
  /// The phone's notifications that are on the Mac now.
  var shown: [String] { state.withLock { $0.shown } }
  func notify(title: String, body: String, id: String) async { state.withLock { $0.notices.append(title) } }
  func show(_ notification: PhoneNotification, from device: String) async { state.withLock { $0.shown.append(notification.id) } }
  func remove(_ ids: [String], from device: String) async { state.withLock { $0.shown.removeAll(where: ids.contains) } }
  func shown(from device: String) async -> [String] { shown }
}

/// The real code, on a clipboard of its own.
@MainActor final class TestPasteboard: Clipboard {
  private let state = Mutex((access: PasteboardAccess.allowed, reads: 0, looks: 0))
  /// `withUniqueName` goes by the clock, so two programs can get the same one.
  let name = NSPasteboard.Name("idk-connect-test-\(UUID().uuidString)")
  private var real: MacPasteboard { MacPasteboard(NSPasteboard(name: name)) }
  var access: PasteboardAccess { get { state.withLock { $0.access } } set { state.withLock { $0.access = newValue } } }
  var reads: Int { state.withLock { $0.reads } }
  var looks: Int { state.withLock { $0.looks } }
  var changeCount: Int {
    state.withLock { $0.looks += 1 }
    return real.changeCount
  }
  func content() -> PasteboardContent {
    state.withLock { $0.reads += 1 }
    return real.content()
  }
  var hasText: Bool { real.hasText }
  func privateText() -> String? { real.privateText() }
  func write(_ text: String) -> Int { real.write(text) }

  var text: String? { NSPasteboard(name: name).string(forType: .string) }
  /// Copies text as another app would.
  func copy(_ text: String?, marks: [String] = []) {
    let pasteboard = NSPasteboard(name: name)
    pasteboard.clearContents()
    if let text { pasteboard.setString(text, forType: .string) }
    for mark in marks { pasteboard.setData(Data(), forType: .init(mark)) }
  }
  deinit { Task { @MainActor [name] in NSPasteboard(name: name).releaseGlobally() } }
}

extension AppNotifier {
  func notify(title: String, body: String, id: String, target: BannerTarget?) async { await notify(title: title, body: body, id: id) }
}

extension AppModel {
  /// For tests that don't transfer anything.
  convenience init(manager: ConnectionManager, notifier: any AppNotifier, defaults: UserDefaults, recoveredFrom: URL? = nil, macName: String = "",
                   permission: any InputPermission = AccessibilityPermission(), pasteboard: any Clipboard) throws {
    let nowhere = FileManager.default.temporaryDirectory.appending(path: "idk-nowhere")
    self.init(manager: manager, notifier: notifier, defaults: defaults, recoveredFrom: recoveredFrom, macName: macName, permission: permission, pasteboard: pasteboard,
              clipboard: ClipboardMonitor(pasteboard: pasteboard, clock: ContinuousClock(), now: { Date() }),
              transfers: Transfers(identity: try .generate(name: "Mac", type: .laptop, now: .now), inbox: FileInbox(incoming: nowhere, downloads: nowhere), connection: { nil }), opener: RecordingOpener(), loginItem: FakeLoginItem())
  }
}

extension Transfer {
  static func sample(deviceID: String, direction: Direction, files: Int = 1, name: String, total: Int64?, state: TransferState, finished: Int = 0, bytes: Int64 = 0, saved: [URL] = []) -> Transfer {
    var transfer = Transfer(deviceID: deviceID, direction: direction, files: files, name: name, total: total)
    (transfer.state, transfer.finished, transfer.bytes, transfer.saved) = (state, finished, bytes, saved)
    return transfer
  }
}

/// Runs nothing.
final class RecordingRunner: CommandRunner {
  private let list = Mutex<[MacCommand.Action]>([])
  var ran: [MacCommand.Action] { list.withLock { $0 } }
  func run(_ action: MacCommand.Action, output: @escaping @Sendable (CommandOutput) async -> Void) async -> Bool {
    list.withLock { $0.append(action) }
    return true
  }
}

/// Shows no dot.
final class FakeSlides: SlidePointer {
  private let state = Mutex((moves: [CGVector](), hides: 0))
  var moves: [CGVector] { state.withLock { $0.moves } }
  var hides: Int { state.withLock { $0.hides } }
  func move(by change: CGVector) async { state.withLock { $0.moves.append(change) } }
  func hide() async { state.withLock { $0.hides += 1 } }
}

/// Makes no sound.
@MainActor final class FakeAlarm: Alarm {
  private(set) var starts = 0
  private(set) var isRinging = false
  nonisolated init() {}
  func start() { (starts, isRinging) = (starts + 1, true) }
  func stop() { isRinging = false }
}

/// A login item that only exists here.
@MainActor final class FakeLoginItem: LoginItem {
  struct Refused: Error {}
  var state = LoginItemState.off
  var isInApplications = true
  /// What macOS makes of switching it on.
  var next = LoginItemState.on
  var fails = false
  nonisolated init() {}
  func set(_ on: Bool) throws {
    if fails { throw Refused() }
    state = on ? next : .off
  }
}

/// Remembers what would be opened.
final class RecordingOpener: Opener {
  private let state = Mutex((links: [String](), files: [[String]]()))
  var links: [String] { state.withLock { $0.links } }
  var files: [[String]] { state.withLock { $0.files } }
  func open(_ link: URL) { state.withLock { $0.links.append(link.absoluteString) } }
  func reveal(_ files: [URL]) { state.withLock { $0.files.append(files.map(\.lastPathComponent)) } }
}

/// Announces nothing, so no test reaches a real phone.
actor NoDiscovery: Discovery {
  let found = AsyncStream<DiscoveredDevice> { _ in }
  let problems = AsyncStream<DiscoveryProblem?> { _ in }
  private(set) var port: Int?
  func start(identity: DeviceIdentity, tcpPort: Int) { port = tcpPort }
  func announce(to savedAddresses: [String]) {}
  func invite(_ address: String) {}
  func stop() {}
}

/// The app without its windows, for use with a simulated phone.
@MainActor final class AppHarness {
  let permission = ChangingPermission()
  let discovery = NoDiscovery()
  let log = ConnectionLog()
  let trust = MemoryTrustStore()
  let banners = RecordingBanners()
  let icons = IconStore(folder: FileManager.default.temporaryDirectory.appending(path: "idk-icons-\(UUID().uuidString)"))
  let pasteboard = TestPasteboard()
  let opener = RecordingOpener()
  let login = FakeLoginItem()
  let defaults = MemoryDefaults()
  let alarm = FakeAlarm()
  let slides = FakeSlides()
  let runner = RecordingRunner()
  let folder = FileManager.default.temporaryDirectory.appending(path: "idk-files-\(UUID().uuidString)")
  var downloads: URL { folder.appending(path: "Downloads") }
  let transfers: Transfers
  let mac: DeviceIdentity
  let manager: ConnectionManager
  let model: AppModel
  let features: Features

  init(power: any PowerSource = FakeMacPower(), callObserver: (any CallObserver)? = nil, pauser: (any CallObserver)? = nil) throws {
    mac = try .generate(name: "Mac", type: .laptop, now: .now)
    let monitor = ClipboardMonitor(pasteboard: pasteboard, clock: ContinuousClock(), now: { Date() })
    let features = Features(trust: trust, notifier: banners, presenter: banners, icons: icons, clipboard: monitor, permission: permission, input: NoInput(), slides: slides, volume: NoMedia(), keys: NoMedia(), nowPlaying: NoMedia(), power: power, calls: banners, muter: callObserver, pauser: pauser, log: log)
    self.features = features
    let manager = ConnectionManager(
      identity: mac, trust: trust, discovery: discovery, listener: LinkListener(ports: 0...0, host: "127.0.0.1"), clock: ContinuousClock(),
      now: { Date() }, log: log, handlers: features.make, usualPhonePort: 1)
    self.manager = manager
    features.manager.withLock { $0 = manager }
    let first = Int.random(in: 20_000...50_000), shares = ModelShares()
    var timing = TransferTiming()
    (timing.wait, timing.pause) = (.seconds(2), .seconds(2))
    transfers = Transfers(
      identity: mac, inbox: FileInbox(incoming: folder.appending(path: "Incoming"), downloads: folder.appending(path: "Downloads")), ports: first...(first + 25),
      host: "127.0.0.1", timing: timing, connection: { manager }, onFinish: { await shares.finished($0) })
    features.sharing.withLock { [transfers] in $0 = (transfers, shares) }
    model = AppModel(manager: manager, notifier: banners, defaults: defaults, permission: permission, pasteboard: pasteboard, clipboard: monitor, transfers: transfers, opener: opener, loginItem: login)
    shares.model = model
    model.forgetNotifications = features.forgetNotifications
    model.alarm = alarm
    model.commandList = features.commandList
    features.messages.withLock { [model] in $0 = { await model.receivedMessages($1, from: $0, $2) } }
    let commands = Features.Commands(runner: runner) { [model] in await model.openCommands() }
    features.commands.withLock { $0 = commands }
    features.ring.withLock { [model] in $0 = { await model.startRinging(for: $0) } }
    model.patience = (.milliseconds(300), .milliseconds(300), .milliseconds(500))
    model.finishWelcome()
  }

  func soon(_ what: Comment, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
      try #require(ContinuousClock.now < deadline, what)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func connect(_ phone: SimulatedPhone) async throws {
    try await phone.connect(toPort: try #require(await discovery.port), targetID: mac.id)
    let id = await phone.identity.id
    try await soon("connected") { model.snapshot.devices.contains { $0.id == id && $0.connection == .connected } }
  }

  /// Starts the manager with this phone paired and connected.
  func start(_ phone: SimulatedPhone, settings: DeviceSettings = .init()) async throws {
    let identity = await phone.identity
    await trust.save(TrustedDevice(id: identity.id, name: identity.name, type: .phone, certificateDER: identity.certificateDER, protocolVersion: 8, settings: settings))
    Task { [model] in await model.follow() }
    Task { [model] in await model.followTransfers() }
    await manager.start()
    try await connect(phone)
  }

  func stop(_ phone: SimulatedPhone) async {
    await transfers.stopAll()
    await manager.stop()
    await phone.stop()
    try? FileManager.default.removeItem(at: folder)
  }

  var device: DeviceSnapshot { get throws { try #require(model.pairedDevices.first) } }
}
