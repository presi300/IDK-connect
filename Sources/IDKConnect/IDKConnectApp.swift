import AppKit
import KDEConnectKit
import SwiftUI

@main
enum IDKConnectApp {
  @MainActor static func main() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.mainMenu = mainMenu()
    // The delegate isn't retained by the app.
    withExtendedLifetime(delegate) { app.run() }
  }
}

/// Puts the parts together and runs them.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private var manager: ConnectionManager?
  private var transfers: Transfers?
  private var muter: CallMuter?
  private var pauser: CallPauser?
  private var updater: SparkleUpdater?
  private var ringWindow: RingWindow?
  private var stopRinging: () -> Void = {}
  private let finderService = FinderService()
  private var statusItem: StatusItem?
  private var systemEvents: SystemEvents?
  private var settingsWindow: NSWindow?
  private var controlWindow: ControlWindow?
  private var messagesWindows: [String: MessagesWindow] = [:]
  private var finderDevices: FinderDevices?
  /// A banner was clicked before there was a panel.
  private var wantsPanel = false
  private var checkPermissions: () async -> Void = {}
  private var showSettingsWindow: () -> Void = {}

  /// From the menu, which is only there for its shortcuts.
  @objc func showSettings() { showSettingsWindow() }

  /// The user may be coming back from System Settings.
  func applicationDidBecomeActive(_ notification: Notification) { Task { await checkPermissions() } }

  func applicationDidFinishLaunching(_ notification: Notification) {
    // Both before launching has finished, or macOS doesn't pass on the files or the banner that started the app.
    NSApp.servicesProvider = finderService
    let notifier = LocalNotifier { [weak self] in self?.openPanel() }
    Task { await launch(notifier) }
  }

  private func openPanel() {
    if let statusItem { statusItem.open() } else { wantsPanel = true }
  }

  private func launch(_ notifier: LocalNotifier) async {
    let directory = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "IDK Connect")
    let identityStore = IdentityStore(directory: directory)
    let identity: DeviceIdentity
    do {
      // Phones show a laptop or a desktop computer. Only one of them has a battery.
      let name = Host.current().localizedName ?? "Mac"
      identity = try identityStore.loadOrCreate(name: name, type: MacPower.read() != nil ? .laptop : .desktop, now: .now)
    } catch {
      return reportUnreadableIdentity(directory)
    }

    let log = ConnectionLog()
    let trust = FileTrustStore(directory: directory)
    let permission = AccessibilityPermission()
    let pasteboard = MacPasteboard()
    let clipboard = ClipboardMonitor(pasteboard: pasteboard, clock: ContinuousClock(), now: { Date() })
    let shares = ModelShares()
    let inbox = FileInbox(incoming: directory.appending(path: "Incoming"), downloads: .downloadsDirectory)
    await inbox.removeLeftovers()
    let power = MacPower()
    let callSound = MacCallSound(), nowPlaying = MacNowPlaying()
    let pauser = CallPauser(source: nowPlaying, keys: MacMediaKeys(), isMicrophoneInUse: callSound.isMicrophoneInUse, clock: ContinuousClock())
    self.pauser = pauser
    let muter = CallMuter(sound: callSound, clock: ContinuousClock()) { await shares.mutedForCall($0) }
    self.muter = muter
    await muter.recover()
    let features = Features(trust: trust, notifier: notifier, presenter: notifier, icons: IconStore(folder: .cachesDirectory.appending(path: directory.lastPathComponent).appending(path: "Icons")),
                            clipboard: clipboard, permission: permission, input: MacInput(permission: permission), slides: MacSlidePointer(), volume: MacVolume(), keys: MacMediaKeys(), nowPlaying: nowPlaying, power: power, calls: notifier, muter: muter, pauser: pauser, log: log)
    let manager = ConnectionManager(
      identity: identity, trust: trust, discovery: LANDiscovery(log: log), listener: LinkListener(), clock: ContinuousClock(),
      now: { Date() }, log: log, handlers: features.make)
    features.manager.withLock { $0 = manager }
    self.manager = manager
    let transfers = Transfers(identity: identity, inbox: inbox, log: log, connection: { manager }, onFinish: { await shares.finished($0) })
    features.sharing.withLock { $0 = (transfers, shares) }
    self.transfers = transfers

    let model = AppModel(manager: manager, notifier: notifier, defaults: .standard, recoveredFrom: await trust.recoveredFrom,
                         macName: identity.name, identityStore: identityStore, log: log, permission: permission, pasteboard: pasteboard, clipboard: clipboard, transfers: transfers)
    shares.model = model
    model.unmute = { await muter.unmuteNow() }
    model.stopMuting = { await muter.stop(for: $0) }
    model.stopPausing = { await pauser.stop(for: $0) }
    model.macHasBattery = power.battery() != nil
    checkPermissions = {
      model.checkLoginItem()
      model.notificationsAllowed = await notifier.isAllowed()
      model.checkClipboardAccess()
      await model.checkPermission()
    }
    Task {
      while true {
        try? await Task.sleep(for: .seconds(2))
        if model.usesInput { await model.checkPermission() }
      }
    }
    model.forgetNotifications = features.forgetNotifications
    notifier.open = { model.open($0) }
    notifier.silence = { await model.silence($0) }
    notifier.respond = { await model.respond(to: $0) }
    model.chooseFiles = { [weak self] in self?.chooseFiles(for: $0, model) }
    model.openSettings = { [weak self] in self?.openSettings(model) }
    model.openControl = { [weak self, weak model] in
      guard let self, let control = model?.phoneControl else { return }
      if controlWindow == nil {
        controlWindow = ControlWindow(control: control) { [weak self, weak model] in
          self?.controlWindow = nil
          model?.controlClosed()
        }
      }
      controlWindow?.show()
    }
    model.openMessagesWindow = { [weak self] messages in
      guard let self else { return }
      let id = messages.deviceID
      let window = messagesWindows[id] ?? MessagesWindow(model: messages) { [weak self] in self?.messagesWindows[id] = nil }
      messagesWindows[id] = window
      window.show()
    }
    model.closeMessagesWindow = { [weak self] in self?.messagesWindows[$0]?.window.close() }
    let ringWindow = RingWindow(model: model)
    self.ringWindow = ringWindow
    model.showRinging = { ringWindow.show() }
    model.hideRinging = { ringWindow.close() }
    stopRinging = { model.stopRinging() }
    model.commandList = features.commandList
    features.messages.withLock { $0 = { await model.receivedMessages($1, from: $0, $2) } }
    let commands = Features.Commands(runner: MacCommandRunner()) { await model.openCommands() }
    features.commands.withLock { $0 = commands }
    features.ring.withLock { $0 = { await model.startRinging(for: $0) } }
    model.closeControl = { [weak self] in self?.controlWindow?.window.close() }
    updater = SparkleUpdater.start(for: model.updates, isInApplications: MacLoginItem().isInApplications)
    statusItem = StatusItem(model: model) {
      Task { await manager.handle(.userOpenedPanel) }
      Task { await self.finderDevices?.tryAgain() }
      model.checkClipboardAccess()
      Task { model.notificationsAllowed = await notifier.isAllowed() }
    }
    if wantsPanel { statusItem?.open() }
    model.closePanel = { [weak self] in self?.statusItem?.close() }
    model.announce = { text in
      NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    showSettingsWindow = { model.openSettings() }
    model.openPanel = { [weak self] in self?.openPanel() }
    finderService.deliver = { files in Task { await model.handOver(files) } }
    Task { await model.follow() }
    Task { await model.followTransfers() }
    let connect = { [weak self] in
      await model.restoreSettings()
      await manager.start()
      // Not before: until then no device seems to be paired, and all would be removed from Finder.
      let (copies, copying) = AsyncStream<(String, FileCopy)>.makeStream()
      Task { for await (id, copy) in copies { model.show(copy, from: id) } }
      let finderDevices = FinderDevices(domains: MacFinderDomains(), clock: ContinuousClock(), log: log, shelf: FinderDevices.shelves(
        manager: manager, doors: features.fileDoors, folder: directory.appending(path: "Files"), macName: identity.name), onFacts: { id, facts in await model.setFilesFacts(facts, for: id) }, onCopy: { copying.yield(($0, $1)) }, onNotice: { await model.show($0) })
      self?.finderDevices = finderDevices
      model.askForFiles = { await finderDevices.ask($0) }
      model.filesFolder = { await finderDevices.folder(of: $0) }
      features.fileDoors.onReady.withLock { $0 = { await finderDevices.canBeAsked($0) } }
      features.fileDoors.onStop.withLock { $0 = { await finderDevices.serverStopped($0) } }
      Task { for await snapshot in await manager.snapshots { await finderDevices.update(FinderDevices.wanted(snapshot)) } }
      let systemEvents = SystemEvents { await manager.handle($0) }
      systemEvents.start()
      self?.systemEvents = systemEvents
      model.notificationsAllowed = await notifier.isAllowed()
      await notifier.requestPermission()
      model.notificationsAllowed = await notifier.isAllowed()
    }
    // Starting is what makes macOS ask for permission, so the user hears why first.
    if model.hasSeenWelcome {
      if model.startupNotice != nil { statusItem?.open() }
      await connect()
    } else {
      model.onWelcomeFinished = { Task { await connect() } }
      statusItem?.open()
    }
  }

  private func chooseFiles(for device: DeviceSnapshot, _ model: AppModel) {
    // The panel would close anyway once the other window is in front.
    statusItem?.close()
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.message = "Choose files to send to \(device.name)"
    panel.prompt = "Send"
    NSApp.activate()
    panel.begin { [weak self] answer in
      guard answer == .OK else { return }
      let files = panel.urls
      Task {
        self?.openPanel()
        await model.share(.files(files), to: device)
      }
    }
  }

  private func openSettings(_ model: AppModel) {
    statusItem?.close()
    if settingsWindow == nil {
      let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
      window.title = "IDK Connect Settings"
      window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
      window.setContentSize(NSSize(width: 720, height: 480))
      window.isReleasedWhenClosed = false
      window.center()
      settingsWindow = window
    }
    NSApp.activate()
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  /// A new identity would silently undo every pairing, so that is left to the user.
  private func reportUnreadableIdentity(_ directory: URL) {
    let alert = NSAlert()
    alert.messageText = "IDK Connect can't read its identity file"
    alert.informativeText = "Your device recognizes this Mac by this file. Restore identity.json from a backup, or move it away to start over and pair again."
    alert.addButton(withTitle: "Show in Finder")
    alert.addButton(withTitle: "Quit")
    NSApp.activate()
    if alert.runModal() == .alertFirstButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting([directory.appending(path: "identity.json")])
    }
    NSApp.terminate(nil)
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // This also puts the volume back.
    stopRinging()
    let wasControlling = controlWindow != nil
    controlWindow?.window.close()
    guard let muter else { return .terminateNow }
    let manager = manager
    (self.muter, self.manager) = (nil, nil)
    // Closing properly lets the phone notice at once, but quitting must not wait for a phone that is gone.
    let stopping = Task { [transfers, pauser] in
      // First, since this Mac must not stay muted. What isn't done in time is done at the next launch.
      await muter.stopAll()
      await pauser?.stopAll()
      // Time to end a drag on the phone.
      if wasControlling { try? await Task.sleep(for: .milliseconds(100)) }
      await transfers?.stopAll()
      await manager?.stop()
    }
    Task {
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await stopping.value }
        group.addTask { try? await Task.sleep(for: .seconds(2)) }
        await group.next()
        sender.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }
}

/// Never visible in a menu bar app, but without it shortcuts such as Paste and Close don't work.
@MainActor func mainMenu() -> NSMenu {
  func submenu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
    let menu = NSMenu(title: title)
    for (title, action, key) in items { menu.addItem(withTitle: title, action: action, keyEquivalent: key) }
    let item = NSMenuItem()
    item.submenu = menu
    return item
  }
  let menu = NSMenu()
  menu.addItem(submenu("IDK Connect", [("Settings…", #selector(AppDelegate.showSettings), ","), ("Quit IDK Connect", #selector(NSApplication.terminate), "q")]))
  menu.addItem(submenu("Edit", [
    ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut), "x"),
    ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a"),
  ]))
  menu.addItem(submenu("Window", [("Close", #selector(NSWindow.performClose), "w"), ("Minimize", #selector(NSWindow.performMiniaturize), "m")]))
  return menu
}
