import AppKit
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
        isChoosingDevice = false
        result = nil
        privateQuestion = nil
        ringQuestion = nil
      }
      updateSearch()
    }
  }
  /// Whether the user opened Add device.
  var isAddingDevice = false {
    didSet {
      isChoosingDevice = false
      updateSearch()
    }
  }
  /// Whether the list of paired devices is open.
  var isChoosingDevice = false
  private(set) var hasSeenWelcome: Bool
  private(set) var macName: String
  private(set) var savedAddresses: [String]
  var isVisible: Bool {
    didSet {
      defaults.set(!isVisible, forKey: Self.hiddenKey)
      Task { [manager, isVisible] in await manager.setVisibleToNewDevices(isVisible) }
    }
  }
  /// What came of the last ping or of sending the clipboard, shown briefly.
  private(set) var result: String?
  /// Whether macOS shows our notifications.
  var notificationsAllowed = true
  /// Whether macOS lets us post input.
  private(set) var isInputAllowed: Bool
  /// The phone that private text would go to if the user agrees, and which text that is.
  private(set) var privateQuestion: (deviceID: String, changeCount: Int)?
  /// Whether macOS lets us read what was copied.
  private(set) var clipboardAccess: PasteboardAccess
  /// macOS has had its chance to ask, so only its settings can help.
  private(set) var hasAskedForClipboard = false
  /// Replies being typed.
  var drafts: [BannerID: String] = [:] {
    didSet {
      let now = Set(drafts.keys)
      if now != typing { typing = now }
    }
  }
  /// The notifications with a draft. Unlike the drafts, this doesn't change with every letter.
  private(set) var typing: Set<BannerID> = []
  /// Replies that didn't go out. They stay until they are sent or discarded.
  private(set) var unsentReplies: [UnsentReply] = []
  private var sending: Set<UUID> = []
  /// Notifications whose answer is on its way.
  private(set) var sendingBanners: Set<BannerID> = []
  /// The notification that was just answered, shown briefly.
  private(set) var answered: BannerID?
  /// Files on their way, and those that need attention.
  private(set) var transfers: [Transfer] = [] { didSet { stayAwake() } }
  /// What Finder is getting. Its own window doesn't say how far that is.
  private(set) var copies: [String: FinderCopies] = [:]
  /// Something that could be sent is held over the panel or the menu bar icon.
  var isDraggingOver = false
  /// The device the user chose last.
  var selectedID: String? {
    didSet {
      isChoosingDevice = false
      defaults.set(selectedID, forKey: Self.selectionKey)
    }
  }

  /// The device whose code is shown. It stays until that pairing ends, so that no other device can take its place
  /// just as the user presses Pair.
  private var pairingID: String?
  private var possibleReplacement: (oldID: String, newID: String)?

  @ObservationIgnored let updates = UpdateModel()
  @ObservationIgnored let manager: ConnectionManager
  @ObservationIgnored var onWelcomeFinished: () -> Void = {}
  @ObservationIgnored var openSettings: () -> Void = {}
  /// Lets the user choose files in a window.
  @ObservationIgnored var chooseFiles: (DeviceSnapshot) -> Void = { _ in }
  /// How long a finished transfer stays in the panel.
  @ObservationIgnored var finishedStay: Duration = .seconds(5)
  /// Most of what Finder gets, such as small pictures, is there before anyone could read about it.
  @ObservationIgnored var copyDelay: Duration = .seconds(1)
  /// Until then, the next file counts as one of the same.
  @ObservationIgnored var copyStay: Duration = .milliseconds(1500)
  @ObservationIgnored private var copyEnding: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private let transferrer: Transfers
  @ObservationIgnored private let clipboard: ClipboardMonitor
  @ObservationIgnored private let opener: any Opener
  @ObservationIgnored private let loginItem: any LoginItem
  @ObservationIgnored var openPanel: () -> Void = {}
  @ObservationIgnored var closePanel: () -> Void = {}
  /// Set while the window for controlling a phone is open.
  private(set) var phoneControl: ControlModel?
  @ObservationIgnored var pointer: any PointerHolder = MacPointer()
  @ObservationIgnored var openControl: () -> Void = {}
  @ObservationIgnored var closeControl: () -> Void = {}
  /// Lets VoiceOver say something that changed without the user's doing.
  @ObservationIgnored var announce: (String) -> Void = { _ in }
  @ObservationIgnored private var activity: (any NSObjectProtocol)?
  @ObservationIgnored private var lastLink: ContinuousClock.Instant?
  @ObservationIgnored var forgetNotifications: (String) async -> Void = { _ in }
  @ObservationIgnored let log: ConnectionLog
  @ObservationIgnored private var connectedSince: [String: ContinuousClock.Instant] = [:]
  /// How long to wait for a phone to connect, to list its notifications and to confirm a reply.
  @ObservationIgnored var patience: (connection: Duration, list: Duration, confirmation: Duration) = (.seconds(10), .seconds(5), .seconds(5))
  @ObservationIgnored private var resultTimer: Task<Void, Never>?
  @ObservationIgnored private var lastCommand: Task<Void, Never>?
  @ObservationIgnored private let permission: any InputPermission
  @ObservationIgnored private let pasteboard: any Clipboard
  @ObservationIgnored private let identityStore: IdentityStore?
  @ObservationIgnored private var search: (isOn: Bool, task: Task<Void, Never>?) = (false, nil)
  @ObservationIgnored private let notifier: any AppNotifier
  @ObservationIgnored private let defaults: UserDefaults
  /// The code last seen from each device that is asking to pair, so that each request is announced once.
  @ObservationIgnored private var seenCodes: [String: String] = [:]
  private static let selectionKey = "selectedDevice"
  private static let welcomeKey = "hasSeenWelcome"
  private static let addressesKey = "savedAddresses"
  private static let noticeKey = "pairingsWereLost"
  private static let keptFilesKey = "keptFiles"
  private static let hiddenKey = "hiddenFromNewDevices"
  private static let commandsKey = "commands"

  init(manager: ConnectionManager, notifier: any AppNotifier, defaults: UserDefaults, recoveredFrom: URL? = nil,
       macName: String = "", identityStore: IdentityStore? = nil, log: ConnectionLog = ConnectionLog(),
       permission: any InputPermission = AccessibilityPermission(), pasteboard: any Clipboard,
       clipboard: ClipboardMonitor, transfers: Transfers, opener: any Opener = MacOpener(), loginItem: any LoginItem = MacLoginItem()) {
    self.manager = manager
    self.clipboard = clipboard
    transferrer = transfers
    self.opener = opener
    self.loginItem = loginItem
    self.notifier = notifier
    self.defaults = defaults
    self.macName = macName
    self.identityStore = identityStore
    self.log = log
    self.permission = permission
    self.pasteboard = pasteboard
    clipboardAccess = pasteboard.access
    isInputAllowed = permission.isGranted
    loginState = loginItem.state
    selectedID = defaults.string(forKey: Self.selectionKey)
    hasSeenWelcome = defaults.bool(forKey: Self.welcomeKey)
    savedAddresses = defaults.stringArray(forKey: Self.addressesKey) ?? []
    isVisible = !defaults.bool(forKey: Self.hiddenKey)
    filesNotices = Self.keptFiles(in: defaults)
    if let saved = defaults.string(forKey: Self.commandsKey) { commands = (try? JSONDecoder().decode([MacCommand].self, from: Data(saved.utf8))) ?? [] }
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

  func showUpdate() {
    closePanel()
    updates.updater?.showUpdate()
  }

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

  // MARK: Clipboard

  func setClipboard(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.clipboard = isOn } }
  }

  /// Sends what is on the clipboard now, also when it isn't kept in sync.
  func sendClipboard(to device: DeviceSnapshot) async {
    privateQuestion = nil
    checkClipboardAccess()
    guard clipboardAccess != .denied else { return say("The clipboard couldn't be sent") }
    let count = pasteboard.changeCount
    switch pasteboard.content() {
    case .nothing: say("There's no text to send")
    case .privateText: privateQuestion = (device.id, count)
    case .text(let text): await sendClipboard(text, to: device.id)
    }
  }

  func answerPrivateQuestion(send isSending: Bool) async {
    guard let question = privateQuestion else { return }
    privateQuestion = nil
    guard isSending else { return }
    let text = pasteboard.privateText()
    // Checked after reading, so it is certainly the text that was asked about.
    guard pasteboard.changeCount == question.changeCount else { return say("The clipboard has changed") }
    await sendClipboard(text ?? "", to: question.deviceID)
  }

  private func sendClipboard(_ text: String, to id: String) async {
    guard !text.isEmpty else { return say("There's no text to send") }
    guard ClipboardHistory.isSendable(text) else { return say("The text is too long to send") }
    do {
      try await manager.send(Packet(type: "kdeconnect.clipboard", body: ["content": .string(text)]), to: id)
      say("Clipboard sent")
    } catch {
      say("The clipboard couldn't be sent")
    }
  }

  /// macOS doesn't tell when this changes.
  func checkClipboardAccess() { if clipboardAccess != pasteboard.access { clipboardAccess = pasteboard.access } }

  /// Reads the clipboard once, so that macOS asks the user.
  func allowClipboard() {
    // Without text there is nothing to read, so macOS wouldn't ask.
    guard pasteboard.hasText else { return say("Copy some text first, then try again") }
    _ = pasteboard.content()
    hasAskedForClipboard = true
    checkClipboardAccess()
  }

  /// Shows what came of something for a moment.
  private func tell(_ text: String) { if isPanelOpen { announce(text) } }

  private func say(_ text: String, for time: Duration = .seconds(3)) {
    tell(text)
    result = text
    resultTimer?.cancel()
    resultTimer = Task {
      guard (try? await Task.sleep(for: time)) != nil else { return }
      result = nil
    }
  }

  // MARK: Opening at login

  private(set) var loginState = LoginItemState.off
  private(set) var loginProblem: String?
  /// macOS keeps this setting, and the user can change it in System Settings too.
  var opensAtLogin: Bool {
    get { loginState != .off }
    set {
      loginProblem = nil
      do { try loginItem.set(newValue) } catch { loginProblem = "macOS didn't accept the change. Try it in System Settings, under Login Items." }
      loginState = loginItem.state
    }
  }
  var canOpenAtLogin: Bool { loginItem.isInApplications || opensAtLogin }
  func checkLoginItem() { loginState = loginItem.state }

  // MARK: Files from Finder

  private(set) var handovers: [Handover] = []
  func handOver(_ files: [URL]) async {
    var handover = Handover(files: files, state: .waiting)
    if connectedDevices.isEmpty {
      // Finder may just have started the app.
      handovers.append(handover)
      openPanel()
      let isWanted = { self.handovers.contains { $0.id == handover.id } }
      if hasSeenWelcome { await wait(for: patience.connection) { !connectedDevices.isEmpty || !isWanted() } }
      guard isWanted() else { return }
      discard(handover)
    }
    let connected = connectedDevices, chosen = pairedDevices.first { $0.id == selectedID } ?? pairedDevices.first
    // Files must never go to a phone that the user didn't have in mind.
    if connected.count == 1, let device = connected.first, pairedDevices.count == 1 || device.id == selectedID {
      return await share(.files(files), to: device)
    }
    if connected.isEmpty { tell(handoverText(Handover(files: files, state: .notSent(phone: chosen?.name)))) }
    handover.state = connected.isEmpty ? .notSent(phone: chosen?.name) : .asking
    handovers.append(handover)
    openPanel()
  }

  func send(_ handover: Handover, to device: DeviceSnapshot) async {
    guard handovers.contains(where: { $0.id == handover.id }) else { return }
    discard(handover)
    selectedID = device.id
    await share(.files(handover.files), to: device)
  }

  func discard(_ handover: Handover) { handovers.removeAll { $0.id == handover.id } }
  var connectedDevices: [DeviceSnapshot] { pairedDevices.filter { $0.connection == .connected } }

  // MARK: Sharing

  func setFiles(_ isOn: Bool, for device: DeviceSnapshot) {
    Task {
      await manager.changeSettings(for: device.id) { $0.files = isOn }
      if !isOn { await transferrer.stop(device.id, .fromDevice) }
    }
  }

  /// Whether something dropped now would go somewhere.
  var canShare: Bool {
    guard case .device(let device) = screen else { return false }
    return device.pairing == .paired && device.connection == .connected
  }

  /// Returns whether there was anything to send.
  func drop(_ pasteboard: NSPasteboard) -> Bool {
    guard canShare, let device = selected, let shared = Shared(pasteboard) else { return false }
    Task { await share(shared, to: device) }
    return true
  }

  func share(_ shared: Shared, to device: DeviceSnapshot) async {
    switch shared {
    case .files(let files):
      do { try await transferrer.send(files, to: device.id) } catch {
        let problem = transferProblem(error as? TransferError ?? .cannotRead)
        say(problem, for: .seconds(6))
        await tellOutside("Nothing was sent", problem)
      }
    case .link(let link): await report("link", device) { try await manager.sendLink(link, to: device.id) }
    case .text(let text):
      guard ClipboardHistory.isSendable(text) else {
        say("The text is too long to send", for: .seconds(6))
        return await tellOutside("The text is too long to send", "Send it as a file instead.")
      }
      await report("text", device) { try await manager.sendText(text, to: device.id) }
    }
  }

  private func report(_ what: String, _ device: DeviceSnapshot, _ send: () async throws -> Void) async {
    do {
      try await send()
      say("\(what.capitalized) sent")
      await tellOutside("\(what.capitalized) sent", "To \(device.name).")
    } catch {
      say("The \(what) couldn't be sent", for: .seconds(6))
      await tellOutside("The \(what) couldn't be sent", "Check that \(device.name) is connected.")
    }
  }

  /// The panel shows results itself, but something can be dropped on the icon while it is closed.
  private func tellOutside(_ title: String, _ body: String) async {
    guard !isPanelOpen else { return }
    await notifier.notify(title: title, body: body, id: LocalNotifier.transferPrefix + UUID().uuidString, target: .panel)
  }

  func cancel(_ transfer: Transfer) async { await transferrer.cancel(transfer.id) }
  func retry(_ transfer: Transfer) async { await transferrer.retry(transfer.id) }
  func remove(_ transfer: Transfer) async { await transferrer.remove(transfer.id) }

  var isTransferring: Bool { transfers.contains { !$0.state.isOver } }

  /// Keeps this Mac from falling asleep by itself, and the app from being slowed down, while files are on their way.
  private func stayAwake() {
    if isTransferring, activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Transferring files")
    } else if !isTransferring, let activity {
      ProcessInfo.processInfo.endActivity(activity)
      self.activity = nil
    }
  }

  /// Keeps up with the transfers until cancelled.
  func followTransfers() async { for await transfers in transferrer.updates { show(transfers) } }
  func show(_ transfers: [Transfer]) { self.transfers = transfers }

  /// Shown until the user closes them.
  private(set) var filesNotices: [FilesNotice] = []
  func show(_ notice: FilesNotice) {
    guard !filesNotices.contains(notice) else { return }
    filesNotices.append(notice)
    saveKeptFiles()
  }
  func dismiss(_ notice: FilesNotice) {
    filesNotices.removeAll { $0 == notice }
    saveKeptFiles()
  }
  func showInFinder(_ folder: URL) { opener.reveal([folder]) }
  private func saveKeptFiles() {
    let kept = filesNotices.compactMap { notice -> [String]? in if case .kept(let device, let folder) = notice { [folder.path, device ?? ""] } else { nil } }
    if kept.isEmpty { defaults.removeObject(forKey: Self.keptFilesKey) } else { defaults.set(kept, forKey: Self.keptFilesKey) }
  }
  static func keptFiles(in defaults: UserDefaults) -> [FilesNotice] {
    (defaults.array(forKey: keptFilesKey) as? [[String]] ?? []).compactMap { $0.count == 2 ? .kept(device: $0[1].isEmpty ? nil : $0[1], folder: URL(filePath: $0[0])) : nil }
  }

  func show(_ copy: FileCopy, from id: String) {
    let before = copies[id]
    if before == nil, copy.isOver { return }
    var now = before ?? FinderCopies()
    now.update(copy)
    copies[id] = now.files.isEmpty ? nil : now
    if before == nil {
      Task { [copyDelay] in
        try? await Task.sleep(for: copyDelay)
        if copies[id]?.id == now.id { copies[id]?.hasTakenAWhile() }
      }
    }
    copyEnding.removeValue(forKey: id)?.cancel()
    guard !now.isActive else { return }
    copyEnding[id] = Task { [copyStay] in
      guard (try? await Task.sleep(for: copyStay)) != nil else { return }
      if copies[id]?.id == now.id { copies[id] = nil }
    }
  }
  /// How far all files on their way are together, from 0 to 1. nil if there are none, or none that say how large they are.
  var fileProgress: Double? {
    let sizes = copies.values.filter(\.isShown).map { ($0.bytes, $0.total) } + transfers.filter { $0.state == .running }.compactMap { transfer in transfer.total.map { (transfer.bytes, $0) } }
    let total = sizes.reduce(0.0) { $0 + Double($1.1) }
    return total > 0 ? min(1, sizes.reduce(0.0) { $0 + Double($1.0) } / total) : nil
  }

  /// Called once for each transfer that is over.
  func finished(_ transfer: Transfer) async {
    let name = name(of: transfer.deviceID)
    switch transfer.state {
    case .failed(let error): tell("\(transferTitle(transfer)). \(transferProblem(error))")
    case .done: tell(transferTitle(transfer))
    default: break
    }
    switch transfer.state {
    case .cancelled: return await transferrer.remove(transfer.id)
    case .failed(let error):
      if !isPanelOpen { await notifier.notify(title: transferTitle(transfer), body: transferProblem(error), id: LocalNotifier.transferPrefix + transfer.id.uuidString, target: .panel) }
    default:
      let what = transfer.files == 1 ? transfer.name : "\(transfer.files) files"
      if transfer.direction == .fromDevice {
        await notifier.notify(title: "\(what) received", body: "From \(name), in your Downloads folder.", id: LocalNotifier.transferPrefix + transfer.id.uuidString, target: .files(transfer.saved))
      } else if !isPanelOpen {
        await notifier.notify(title: "\(what) sent", body: "To \(name).", id: LocalNotifier.transferPrefix + transfer.id.uuidString, target: .panel)
      }
      try? await Task.sleep(for: finishedStay)
      await transferrer.remove(transfer.id)
    }
  }

  private func name(of id: String) -> String { snapshot.devices.first { $0.id == id }?.name ?? "your device" }

  func receivedText(_ text: String, from id: String) async {
    clipboard.place(text)
    await notifier.notify(title: "Text copied from \(name(of: id))", body: String(text.prefix(200)), id: LocalNotifier.sharePrefix + UUID().uuidString, target: nil)
  }

  /// Opens a web link. A phone that sends many must not fill the screen with windows.
  func receivedLink(_ text: String, from id: String) async {
    let link = webLink(text)
    if let link, lastLink.map({ ContinuousClock.now - $0 >= .seconds(2) }) ?? true {
      lastLink = .now
      return opener.open(link)
    }
    await notifier.notify(title: "Link from \(name(of: id))", body: String(text.prefix(200)), id: LocalNotifier.sharePrefix + UUID().uuidString, target: link.map { .link($0) })
  }

  /// Does what clicking a notification of ours stands for.
  func open(_ target: BannerTarget) {
    switch target {
    case .panel: break
    case .link(let link): if let link = webLink(link.absoluteString) { opener.open(link) }
    case .files(let files):
      let there = files.filter { FileManager.default.fileExists(atPath: $0.path) }
      if !there.isEmpty { opener.reveal(there) }
    }
  }

  // MARK: Notifications

  func setNotifications(_ isOn: Bool, for device: DeviceSnapshot) {
    Task {
      await manager.changeSettings(for: device.id) { $0.notifications = isOn }
      if !isOn { await forgetNotifications(device.id) }
    }
  }

  private func current(_ notificationID: String, _ deviceID: String) -> PhoneNotification? {
    snapshot.devices.first { $0.id == deviceID }?.notifications.first { $0.id == notificationID }
  }

  func dismiss(_ notification: PhoneNotification, on device: DeviceSnapshot) async {
    guard notification.isClearable else { return }
    try? await manager.dismiss(notification.id, on: device.id)
  }

  /// Returns whether it was sent. If not, it is among the unsent ones.
  @discardableResult
  func reply(_ text: String, to notification: PhoneNotification, on device: DeviceSnapshot) async -> Bool {
    drafts[BannerID(device: device.id, notification: notification.id)] = nil
    guard !isBlank(text) else { return false }
    return await sendNew(UnsentReply(deviceID: device.id, notificationID: notification.id, title: notification.heading, text: text), replyID: notification.replyID)
  }

  private func sendNew(_ reply: UnsentReply, replyID: String?) async -> Bool {
    sending.insert(reply.id)
    sendingBanners.insert(reply.banner)
    let problem = await send(reply, replyID: replyID)
    sending.remove(reply.id)
    sendingBanners.remove(reply.banner)
    guard let problem else { return true }
    var reply = reply
    reply.problem = problem
    unsentReplies.append(reply)
    tell(unsentText(reply.title, problem))
    return false
  }

  func sendAgain(_ reply: UnsentReply) async {
    // A second click must not send it twice.
    guard unsentReplies.contains(where: { $0.id == reply.id }), sending.insert(reply.id).inserted else { return }
    let problem = await send(reply, replyID: nil)
    sending.remove(reply.id)
    if let problem, let index = unsentReplies.firstIndex(where: { $0.id == reply.id }) {
      unsentReplies[index].problem = problem
      tell(unsentText(reply.title, problem))
    } else {
      discard(reply)
    }
  }

  private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  func discard(_ reply: UnsentReply) { unsentReplies.removeAll { $0.id == reply.id } }

  func isSending(_ reply: UnsentReply) -> Bool { sending.contains(reply.id) }

  /// What to say about it now. The phone may have listed the notification since.
  func problem(of reply: UnsentReply) -> UnsentReply.Problem {
    reply.problem == .gone && current(reply.notificationID, reply.deviceID) != nil ? .notSent : reply.problem
  }

  /// `replyID` is used if the phone hasn't listed the notification, which may be because it has only just connected.
  /// Returns nil once the phone has it.
  private func send(_ reply: UnsentReply, replyID: String?) async -> UnsentReply.Problem? {
    if replyID == nil, let since = connectedSince[reply.deviceID] {
      let left = patience.list - (ContinuousClock.now - since)
      await wait(for: left) { current(reply.notificationID, reply.deviceID) != nil }
    }
    guard isConnected(reply.deviceID) else { return .notSent }
    // The ID for replying may have changed since.
    guard let replyID = current(reply.notificationID, reply.deviceID)?.replyID ?? replyID else { return .gone }
    do {
      try await manager.reply(reply.text, to: replyID, on: reply.deviceID, within: patience.confirmation)
    } catch ManagerError.notConnected {
      return .notSent
    } catch {
      return .notConfirmed
    }
    answered = reply.banner
    tell("Reply sent")
    Task {
      try? await Task.sleep(for: .seconds(3))
      if answered == reply.banner { answered = nil }
    }
    return nil
  }

  private func isConnected(_ id: String) -> Bool { snapshot.devices.contains { $0.id == id && $0.connection == .connected } }

  private func wait(for limit: Duration, until condition: () -> Bool) async {
    let deadline = ContinuousClock.now + limit
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
  }

  /// Notifications with a button being pressed, so that a second click doesn't press it twice.
  private(set) var pressing: Set<BannerID> = []

  func press(_ action: String, of notification: PhoneNotification, on device: DeviceSnapshot) async {
    let banner = BannerID(device: device.id, notification: notification.id)
    guard pressing.insert(banner).inserted else { return }
    let problem = await press(action, of: banner, heading: notification.heading, text: notification.text)
    pressing.remove(banner)
    if let problem { say(problem, for: .seconds(6)) } else { say("Sent to \(device.name)") }
  }

  /// Returns what went wrong. It is never tried again later, since a late "Delete" could surprise.
  private func press(_ action: String, of banner: BannerID, heading: String, text: String) async -> String? {
    let name = snapshot.devices.first { $0.id == banner.device }?.name ?? "The device"
    do {
      try await manager.press(action, of: banner.notification, on: banner.device) { $0.heading == heading && $0.text == text }
      return nil
    } catch ManagerError.changed {
      return "That notification has changed."
    } catch ManagerError.notConnected {
      return "It couldn't be sent. \(name) isn't connected."
    } catch {
      return "It may not have reached \(name). Check the device before trying again."
    }
  }

  /// Does what the user chose in a banner. That may have started the app, so the phone gets a moment to connect.
  func respond(to response: BannerResponse) async {
    switch response.choice {
    case .open: await open(response)
    case .dismiss:
      await wait(for: patience.connection) { current(response.notification, response.device) != nil }
      guard current(response.notification, response.device)?.isClearable == true else { return }
      try? await manager.dismiss(response.notification, on: response.device)
    case .action(let action):
      await wait(for: patience.connection) { isConnected(response.device) }
      if isConnected(response.device) { await wait(for: patience.list) { current(response.notification, response.device) != nil } }
      guard let problem = await press(action, of: BannerID(device: response.device, notification: response.notification), heading: response.title, text: response.text) else { return }
      let name = snapshot.devices.first { $0.id == response.device }?.name ?? "your device"
      await notifier.notify(title: "Not sent to \(name)", body: problem, id: LocalNotifier.unsentPrefix + UUID().uuidString)
    case .reply(let text):
      guard !isBlank(text) else { return }
      let reply = UnsentReply(deviceID: response.device, notificationID: response.notification, title: response.title, text: text)
      await wait(for: patience.connection) { isConnected(response.device) }
      guard await !sendNew(reply, replyID: response.replyID), !isPanelOpen else { return }
      // The panel, which shows the unsent text, is probably closed. It should open at this phone.
      selectedID = response.device
      await notifier.notify(title: "Your reply may not have arrived", body: "Open IDK Connect to try again.", id: LocalNotifier.unsentPrefix + reply.id.uuidString)
    }
  }

  /// Opens the conversation if it was about a text message, else the panel.
  private func open(_ response: BannerResponse) async {
    selectedID = response.device
    let conversation = { [self] in messages[response.device]?.store.conversation(of: response.text, shownAt: response.shownAt) }
    // The click may have started the app, before it knows the device and has its list. At any other time the panel must open at once.
    let isStarting = ContinuousClock.now - began < .seconds(15)
    await wait(for: patience.list) {
      guard let device = snapshot.devices.first(where: { $0.id == response.device }) else { return !isStarting }
      return conversation() != nil || !device.settings.readsMessages || messages[device.id]?.hasList == true || (device.connection != .connected && !isStarting)
    }
    guard readsMessages(response.device), let model = messages[response.device], let id = conversation() else { return openPanel() }
    closePanel()
    model.select(.conversation(id), toWrite: true)
    openMessagesWindow(model)
  }
  @ObservationIgnored private let began = ContinuousClock.now
  private func readsMessages(_ id: String) -> Bool { snapshot.devices.first { $0.id == id }?.settings.readsMessages == true }

  /// What was being typed is kept when its notification goes away.
  private func rescueDrafts(from old: ManagerSnapshot) {
    for (banner, text) in drafts where current(banner.notification, banner.device) == nil {
      drafts[banner] = nil
      guard !isBlank(text) else { continue }
      let device = old.devices.first { $0.id == banner.device }
      let title = device?.notifications.first { $0.id == banner.notification }?.heading ?? device?.name ?? ""
      unsentReplies.append(UnsentReply(deviceID: banner.device, notificationID: banner.notification, title: title, text: text))
    }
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

  func answerOffer(accepts: Bool, for device: DeviceSnapshot) {
    setRemoteInput(accepts, for: device)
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

  // MARK: Calls

  /// Phones that have been asked to stop ringing for this call.
  private(set) var silenced: Set<String> = []
  func silence(_ id: String) async {
    guard let device = snapshot.devices.first(where: { $0.id == id }), device.call?.phase == .ringing, silenced.insert(id).inserted else { return }
    do {
      try await manager.silenceRinger(id)
      say("Asked \(device.name) to stop ringing")
    } catch {
      silenced.remove(id)
      say("\(device.name) couldn't be asked to stop ringing.", for: .seconds(6))
      await tellOutside("\(device.name) couldn't be asked to stop ringing", "Silence it on the device.")
    }
  }
  func setCallAlerts(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.callAlerts = isOn } }
  }

  /// Whether this Mac is muted because of a call.
  var isMutedForCall = false
  @ObservationIgnored var unmute: () async -> Void = {}
  /// Ends muting for a phone that was unpaired, or for which it was switched off.
  @ObservationIgnored var stopMuting: (String) async -> Void = { _ in }

  /// Plays again what was paused for a device that was unpaired, or for which it was switched off.
  @ObservationIgnored var stopPausing: (String) async -> Void = { _ in }

  func setPauseDuringCalls(_ isOn: Bool, for device: DeviceSnapshot) {
    change(device, isTurningOn: isOn) { $0.pauseDuringCalls = isOn }
    if !isOn { Task { await stopPausing(device.id) } }
  }

  func setMuteDuringCalls(_ isOn: Bool, for device: DeviceSnapshot) {
    Task {
      await manager.changeSettings(for: device.id) { $0.muteDuringCalls = isOn }
      if !isOn { await stopMuting(device.id) }
    }
  }

  // MARK: Ringing

  /// The device that the panel asks about before it rings.
  private(set) var ringQuestion: String?
  /// Opens the window, or brings it to the front. There is one for all phones.
  func controlPhone(_ device: DeviceSnapshot) {
    if phoneControl?.deviceID != device.id {
      if phoneControl != nil { closeControl(); controlClosed() }
      phoneControl = ControlModel(device: device, manager: manager, pointer: pointer, defaults: defaults)
    }
    closePanel()
    openControl()
  }

  /// The user closed the window.
  func controlClosed() {
    phoneControl?.end()
    phoneControl = nil
  }

  // MARK: Commands

  static let builtInActions: [MacCommand.Action] = [.lockScreen, .displayOff, .screenSaver]
  /// What phones can run here, if they are allowed to.
  private(set) var commands: [MacCommand] = [] {
    didSet {
      if let data = try? JSONEncoder().encode(commands) { defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.commandsKey) }
      commandList?.set(commands)
    }
  }
  private var filesFacts: [String: FilesFacts] = [:]
  @ObservationIgnored var askForFiles: @Sendable (_ id: String) async -> Void = { _ in }
  @ObservationIgnored var filesFolder: @Sendable (_ id: String) async -> URL? = { _ in nil }
  @ObservationIgnored var commandList: CommandList? { didSet { commandList?.set(commands) } }
  @ObservationIgnored var loadShortcuts: () async -> [Shortcut] = { await MacCommandRunner.allShortcuts() }
  /// Which part of the settings shows: a device's ID, or one of these.
  var settingsPage: String? = AppModel.generalPage
  static let generalPage = "general", commandsPage = "commands"

  func addCommand(named name: String, _ action: MacCommand.Action) {
    if case .custom = action {} else if commands.contains(where: { $0.action == action }) { return }
    commands.append(MacCommand(id: UUID().uuidString, name: name, action: action))
  }

  func renameCommand(_ id: String, to name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, let index = commands.firstIndex(where: { $0.id == id }), commands[index].name != name else { return }
    commands[index].name = name
  }

  /// Adds a custom command, or changes the one with this ID. Returns whether it could.
  func saveCustomCommand(_ id: String?, named name: String, line: String) -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines), line = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !line.isEmpty else { return false }
    guard let id else {
      addCommand(named: name, .custom(line: line))
      return true
    }
    guard let index = commands.firstIndex(where: { $0.id == id }) else { return false }
    commands[index] = MacCommand(id: id, name: name, action: .custom(line: line))
    return true
  }

  func removeCommand(_ id: String) { commands.removeAll { $0.id == id } }

  func setRunsCommands(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.runsCommands = isOn } }
  }

  func setShowsFiles(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.showsFiles = isOn } }
  }
  // MARK: Text messages

  /// For each device whose messages are shown here.
  private(set) var messages: [String: MessagesModel] = [:]
  /// The one of the latest connection. An earlier one can be late.
  @ObservationIgnored private var messagesHandlers: [String: MessagesHandler] = [:]
  @ObservationIgnored var openMessagesWindow: (MessagesModel) -> Void = { _ in }
  @ObservationIgnored var closeMessagesWindow: (_ id: String) -> Void = { _ in }

  func showsMessagesSwitch(for device: DeviceSnapshot) -> Bool { device.settings.readsMessages || device.abilities.contains(.messages) }
  func setReadsMessages(_ isOn: Bool, for device: DeviceSnapshot) {
    if !isOn { forgetMessages(from: device.id) }
    Task { await manager.changeSettings(for: device.id) { $0.readsMessages = isOn } }
  }
  func openMessages(_ device: DeviceSnapshot) {
    guard device.settings.readsMessages else { return }
    closePanel()
    openMessagesWindow(messagesModel(for: device.id, name: device.name))
  }
  private func messagesModel(for id: String, name: String) -> MessagesModel {
    if let model = messages[id] { return model }
    let model = MessagesModel(deviceID: id, deviceName: name) { [manager] in try await manager.sendMessage($0, to: $1, sim: $2, on: id) }
    model.saveFile = { [transferrer] in try await transferrer.save($0, name: $1, modified: $2) }
    model.showInFinder = { [opener] in opener.reveal([$0]) }
    messages[id] = model
    return model
  }
  private func forgetMessages(from id: String) {
    messagesHandlers[id] = nil
    guard messages.removeValue(forKey: id) != nil else { return }
    closeMessagesWindow(id)
  }

  func receivedMessages(_ event: MessagesEvent, from id: String, _ handler: MessagesHandler) async {
    // It must not come back after it was switched off or unpaired.
    guard await manager.wantsMessages(from: id) else { return forgetMessages(from: id) }
    let model = messagesModel(for: id, name: name(of: id))
    if case .started = event {
      messagesHandlers[id] = handler
      model.connected(MessagesLine(page: { try await handler.page(of: $0, before: $1) }, file: { try await handler.file($0) }, askAgain: { await handler.askAgain() }))
    } else if messagesHandlers[id] === handler { model.handle(event) }
  }

  // MARK: Files in Finder

  func setFilesFacts(_ facts: FilesFacts?, for id: String) { filesFacts[id] = facts }
  func filesGuide(for device: DeviceSnapshot) -> FilesGuide? {
    guard device.settings.showsFiles, let facts = filesFacts[device.id] else { return nil }
    return FilesGuide(facts, device: device.name, isConnected: device.connection == .connected)
  }
  func canShowFiles(of device: DeviceSnapshot) -> Bool { device.connection == .connected && filesGuide(for: device)?.button == .showInFinder }
  func follow(_ action: FilesGuide.Action, for device: DeviceSnapshot) {
    switch action {
    case .openSettings: opener.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems")!)
    case .tryAgain: Task { [askForFiles] in await askForFiles(device.id) }
    case .showInFinder:
      Task {
        guard let folder = await filesFolder(device.id) else { return }
        opener.open(folder)
        closePanel()
      }
    }
  }
  /// While the device is away, it can only be switched off.
  func showsFilesSwitch(for device: DeviceSnapshot) -> Bool { device.settings.showsFiles || device.abilities.contains(.files) }

  /// The user wants to add one from the phone.
  func openCommands() {
    settingsPage = Self.commandsPage
    openSettings()
  }

  // MARK: Ringing here

  /// The phone that makes this Mac ring.
  private(set) var ringing: String?
  /// Nobody may be there to stop it.
  @ObservationIgnored var ringingLimit: Duration = .seconds(60)
  @ObservationIgnored var alarm: any Alarm = MacAlarm()
  @ObservationIgnored var showRinging: () -> Void = {}
  @ObservationIgnored var hideRinging: () -> Void = {}
  @ObservationIgnored private var ringingTimer: Task<Void, Never>?

  func startRinging(for name: String) {
    ringingTimer?.cancel()
    ringingTimer = Task { [ringingLimit] in
      guard (try? await Task.sleep(for: ringingLimit)) != nil else { return }
      stopRinging()
    }
    let isNew = ringing == nil
    ringing = name
    if isNew { alarm.start() }
    showRinging()
  }

  func stopRinging() {
    guard ringing != nil else { return }
    ringingTimer?.cancel()
    ringing = nil
    alarm.stop()
    hideRinging()
  }

  func setRingsMac(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.ringsMac = isOn } }
  }

  // MARK: Ringing the phone

  func askToRing(_ device: DeviceSnapshot) {
    result = nil
    ringQuestion = device.id
  }
  func cancelRinging() { ringQuestion = nil }

  func ring(_ device: DeviceSnapshot) async {
    ringQuestion = nil
    do {
      try await manager.ring(device.id)
      say("Asked \(device.name) to ring. Stop it on the device.", for: .seconds(6))
    } catch {
      say("\(device.name) couldn't be asked to ring.", for: .seconds(6))
    }
  }

  var macHasBattery = false
  func setShowsMacBattery(_ isOn: Bool, for device: DeviceSnapshot) {
    Task { await manager.changeSettings(for: device.id) { $0.showsMacBattery = isOn } }
  }

  func ping(_ device: DeviceSnapshot) {
    Task {
      do {
        try await manager.send(Packet(type: "kdeconnect.ping"), to: device.id)
        say("Ping sent")
      } catch {
        say("The ping couldn't be sent")
      }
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
    let old = self.snapshot, paired = Set(pairedDevices.map(\.id))
    self.snapshot = snapshot
    if pairedDevices.count < 2 { isChoosingDevice = false }
    rescueDrafts(from: old)
    silenced.formIntersection(snapshot.devices.filter { $0.call?.phase == .ringing }.map(\.id))
    for device in snapshot.devices {
      let before = old.devices.first { $0.id == device.id }
      if device.pairing == .paired, before?.pairing == .paired {
        if device.connection == .connected, before?.connection != .connected { tell("Connected to \(device.name)") }
        if let call = device.call, call.phase == .ringing, call != before?.call { tell("Incoming call from \(call.caller ?? "unknown caller")") }
        if device.connection != .connected, before?.connection == .connected { tell("\(device.name) disconnected") }
      }
      if let failure = device.pairingFailure, failure != before?.pairingFailure, let text = pairingFailureText(failure) { tell(text) }
      if device.connection != .connected { connectedSince[device.id] = nil } else if connectedSince[device.id] == nil { connectedSince[device.id] = .now }
    }
    if let phoneControl {
      let device = pairedDevices.first { $0.id == phoneControl.deviceID }
      phoneControl.update(device)
      if device == nil { closeControl(); controlClosed() }
    }
    for device in pairedDevices {
      messages[device.id]?.rename(device.name)
      if !device.settings.readsMessages, old.devices.first(where: { $0.id == device.id })?.settings.readsMessages == true { forgetMessages(from: device.id) }
    }
    for id in paired.subtracting(pairedDevices.map(\.id)) {
      forgetMessages(from: id)
      unsentReplies.removeAll { $0.deviceID == id }
      Task { [forgetNotifications, stopMuting, stopPausing, transferrer] in
        await stopMuting(id)
        await stopPausing(id)
        await transferrer.stop(id)
        await forgetNotifications(id)
      }
    }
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

extension PhoneNotification {
  /// Whom or what it is about.
  var heading: String { title.isEmpty ? appName : title }
}

extension DeviceSnapshot {
  /// Whether anything is switched on that needs the Accessibility permission.
  var usesInput: Bool { settings.remoteInput || settings.macMedia || settings.pauseDuringCalls }

  var isPairing: Bool {
    switch pairing {
    case .requested, .requestedByPeer: true
    case .unpaired, .paired: false
    }
  }

  /// The code to compare when the device is asking to pair.
  var requestedCode: String? { if case .requestedByPeer(let code) = pairing { code } else { nil } }
}
