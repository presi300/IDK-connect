import AppKit
import IOKit.ps
import KDEConnectKit
import SwiftUI
import Synchronization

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
  private var statusItem: StatusItem?
  private var systemEvents: SystemEvents?
  private var settingsWindow: NSWindow?
  private var checkNotifications: () async -> Void = {}

  /// The user may be coming back from System Settings.
  func applicationDidBecomeActive(_ notification: Notification) { Task { await checkNotifications() } }

  func applicationDidFinishLaunching(_ notification: Notification) { Task { await launch() } }

  private func launch() async {
    let directory = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "IDK Connect")
    let identityStore = IdentityStore(directory: directory)
    let identity: DeviceIdentity
    do {
      let name = Host.current().localizedName ?? "Mac"
      identity = try identityStore.loadOrCreate(name: name, type: hasBattery() ? .laptop : .desktop, now: .now)
    } catch {
      return reportUnreadableIdentity(directory)
    }

    let log = ConnectionLog()
    let trust = FileTrustStore(directory: directory)
    let notifier = LocalNotifier { [weak self] in self?.statusItem?.open() }
    let features = Features(trust: trust, notifier: notifier)
    let manager = ConnectionManager(
      identity: identity, trust: trust, discovery: LANDiscovery(log: log), listener: LinkListener(), clock: ContinuousClock(),
      now: { Date() }, log: log, handlers: features.make)
    features.manager.withLock { $0 = manager }
    self.manager = manager

    let model = AppModel(manager: manager, notifier: notifier, defaults: .standard, recoveredFrom: await trust.recoveredFrom,
                         macName: identity.name, identityStore: identityStore, log: log)
    checkNotifications = { model.notificationsAllowed = await notifier.isAllowed() }
    model.openSettings = { [weak self] in self?.openSettings(model) }
    statusItem = StatusItem(model: model) {
      Task { await manager.handle(.userOpenedPanel) }
      Task { model.notificationsAllowed = await notifier.isAllowed() }
    }
    Task { await model.follow() }
    let connect = { [weak self] in
      await model.restoreSettings()
      await manager.start()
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
    alert.informativeText = "Your phone recognizes this Mac by this file. Restore identity.json from a backup, or move it away to start over and pair again."
    alert.addButton(withTitle: "Show in Finder")
    alert.addButton(withTitle: "Quit")
    NSApp.activate()
    if alert.runModal() == .alertFirstButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting([directory.appending(path: "identity.json")])
    }
    NSApp.terminate(nil)
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let manager else { return .terminateNow }
    self.manager = nil
    // Closing properly lets the phone notice at once, but quitting must not wait for a phone that is gone.
    let stopping = Task { await manager.stop() }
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

/// Makes the features for each connected device.
private final class Features: Sendable {
  let manager = Mutex<ConnectionManager?>(nil)
  private let trust: any TrustStore
  private let notifier: any UserNotifier
  private let batteryAlerts = Mutex<[String: LowBatteryAlert]>([:])

  init(trust: any TrustStore, notifier: any UserNotifier) {
    self.trust = trust
    self.notifier = notifier
  }

  func make(_ context: FeatureContext) -> [any FeatureHandler] {
    let id = context.id, name = context.name
    let alert = batteryAlerts.withLock { alerts in
      let alert = alerts[id] ?? LowBatteryAlert()
      alerts[id] = alert
      return alert
    }
    return [
      BatteryHandler(
        deviceName: name, alert: alert, alertEnabled: { [trust] in await trust.device(id: id)?.settings.lowBatteryAlert ?? true },
        notifier: notifier, onChange: { [weak self] level in await self?.manager.withLock { $0 }?.updateBattery(level, for: id) }),
      PingHandler(deviceName: name, notifier: notifier),
    ]
  }
}

/// Phones show a laptop or a desktop computer. Only one of them has a battery.
private func hasBattery() -> Bool {
  guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
  return sources.contains { source in
    let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
    return details?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
  }
}

/// Never visible in a menu bar app, but without it shortcuts such as Paste and Close don't work.
@MainActor private func mainMenu() -> NSMenu {
  func submenu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
    let menu = NSMenu(title: title)
    for (title, action, key) in items { menu.addItem(withTitle: title, action: action, keyEquivalent: key) }
    let item = NSMenuItem()
    item.submenu = menu
    return item
  }
  let menu = NSMenu()
  menu.addItem(submenu("IDK Connect", [("Quit IDK Connect", #selector(NSApplication.terminate), "q")]))
  menu.addItem(submenu("Edit", [
    ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut), "x"),
    ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a"),
  ]))
  menu.addItem(submenu("Window", [("Close", #selector(NSWindow.performClose), "w"), ("Minimize", #selector(NSWindow.performMiniaturize), "m")]))
  return menu
}
