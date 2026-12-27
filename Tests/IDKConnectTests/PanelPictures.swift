import AppKit
import KDEConnectKit
import SwiftUI
import Testing
@testable import IDKConnect

/// Draws the panel in every state, without showing anything on screen, so that it can be looked at:
///   IDK_PICTURES=<folder> scripts/test --filter PanelPictures
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IDK_PICTURES"] != nil || ProcessInfo.processInfo.environment["IDK_WEBSITE"] != nil))
struct PanelPictures {
  private struct SilentNotifier: AppNotifier { func notify(title: String, body: String, id: String) async {} }

  private func phone(_ connection: ConnectionState = .connected, _ pairing: PairingState = .paired, id: String = "a", name: String = "Nothing Phone 2a", type: DeviceType = .phone,
                     battery: Int? = nil, failure: PairingFailure? = nil, reinstallOf: String? = nil, settings change: (inout DeviceSettings) -> Void = { $0.hasSeenRemoteOffer = true }) -> DeviceSnapshot {
    var settings = DeviceSettings()
    change(&settings)
    return DeviceSnapshot(id: id, name: name, type: type, connection: connection, pairing: pairing, pairingFailure: failure,
                   battery: battery.map { BatteryLevel(percent: $0, charging: $0 > 50) }, lastSeen: .now.addingTimeInterval(-240), likelyReinstallOf: reinstallOf, settings: settings,
                   abilities: connection == .connected ? Set(PhoneAbility.allCases) : [])
  }

  private func model(_ devices: [DeviceSnapshot], welcomed: Bool = true, damaged: Bool = false, pasteboard: TestPasteboard = .init()) throws -> AppModel {
    let manager = ConnectionManager(
      identity: try .generate(name: "Mac", type: .laptop, now: .now), trust: MemoryTrustStore(), discovery: LANDiscovery(),
      listener: LinkListener(), clock: ContinuousClock(), now: { Date() }, log: ConnectionLog(), handlers: { _ in [] })
    let model = try AppModel(manager: manager, notifier: SilentNotifier(), defaults: MemoryDefaults(),
                         recoveredFrom: damaged ? URL(filePath: "/x") : nil, macName: "Studio", permission: FakePermission(isGranted: false), pasteboard: pasteboard)
    if welcomed { model.finishWelcome() }
    model.show(ManagerSnapshot(devices: devices, nextAttempt: .now.addingTimeInterval(12)))
    return model
  }

  private func playing(_ change: (inout PhonePlayer) -> Void) -> DeviceSnapshot {
    var player = PhonePlayer(name: "Spotify")
    player.title = "Northern Lights"
    player.artist = "The Testers"
    player.isPlaying = true
    player.canSeek = true
    player.position = .seconds(72)
    player.positionDate = .now
    player.length = .seconds(225)
    player.volume = 40
    change(&player)
    var device = phone(battery: 82)
    device.media = player
    device.signals = [MobileSignal(level: 3, network: "5G"), MobileSignal(level: 1, network: "LTE")]
    return device
  }

  private func notified(_ count: Int, connection: ConnectionState = .connected, _ change: (inout PhoneNotification) -> Void = { _ in }) -> DeviceSnapshot {
    var device = phone(connection, battery: 82)
    device.notifications = (0..<count).map { number in
      var notification = PhoneNotification(id: "\(number)", arrived: .now)
      notification.appName = ["Signal", "Calendar", "Mail"][number % 3]
      notification.title = ["Ann", "Dentist at 14:30", "Your parcel is on its way"][number % 3]
      notification.text = ["Are you coming tonight? We could meet at the station at seven.", "Tomorrow", "It should arrive on Monday between 9:00 and 12:00."][number % 3]
      notification.time = .now.addingTimeInterval(-90_000 * Double(number % 2))
      notification.isClearable = number != 1
      notification.replyID = number % 3 == 0 ? "r" : nil
      change(&notification)
      return notification
    }
    return device
  }

  private func calling(_ phase: PhoneCall.Phase, _ caller: String?) -> DeviceSnapshot {
    var device = phone(battery: 82)
    device.call = PhoneCall(phase: phase, caller: caller)
    return device
  }

  private func transferring(_ transfers: [Transfer]) throws -> AppModel {
    let model = try model([phone(battery: 82)])
    model.show(transfers)
    return model
  }

  /// Everything the panel can show.
  func states() async throws -> [(String, AppModel)] {
    let adding = try model([phone(), phone(.connected, .unpaired, id: "b", name: "Pixel 9", failure: .clocksDiffer), phone(.connected, .unpaired, id: "c", name: "Kitchen tablet")])
    adding.isAddingDevice = true
    let replacing = try model([phone(.disconnected(.notAnswering)), phone(.connected, .requested(code: "1"), id: "b", reinstallOf: "a")])
    replacing.show(ManagerSnapshot(devices: [phone(.disconnected(.notAnswering)), phone(id: "b", battery: 70)], nextAttempt: nil))
    let offline = try model([])
    offline.show(ManagerSnapshot(devices: [], nextAttempt: nil, problem: .portsInUse))
    let long = String(repeating: "W", count: 32)
    let replying = try model([notified(2)])
    replying.drafts[BannerID(device: "a", notification: "0")] = "Yes, see you at the station"
    let unsent = try model([notified(1)])
    await unsent.reply("Yes, see you at the station at seven", to: unsent.selected!.notifications[0], on: unsent.selected!)
    let lost = try model([notified(1)])
    lost.drafts[BannerID(device: "a", notification: "0")] = "Half a reply"
    lost.show(ManagerSnapshot(devices: [phone(.disconnected(.notAnswering))], nextAttempt: nil))
    let secret = TestPasteboard(), paused = TestPasteboard(), blocked = TestPasteboard()
    secret.copy("secret", marks: ["org.nspasteboard.ConcealedType"])
    paused.access = .mustAsk
    blocked.access = .denied
    let asking = try model([phone(battery: 82)], pasteboard: secret)
    await asking.sendClipboard(to: asking.selected!)
    let refused = try model([phone(battery: 82)], pasteboard: blocked)
    await refused.sendClipboard(to: refused.selected!)
    let ringing = try model([phone(battery: 82)])
    ringing.askToRing(ringing.selected!)
    let muted = try model([calling(.talking, "Ann Example")])
    muted.isMutedForCall = true
    let dropping = try model([phone(battery: 82)])
    dropping.isDraggingOver = true
    let handed = try model([phone(battery: 82), phone(id: "b", name: "Work phone")])
    await handed.handOver([URL(filePath: "/tmp/holiday.jpg")])
    let choosing = try model([phone(battery: 82), phone(id: "b", name: "ThinkPad", type: .laptop, battery: 64), phone(.disconnected(.notAnswering), id: "c", name: "Desktop at home", type: .desktop),
                              phone(.connecting, id: "d", name: long, type: .tablet)])
    choosing.isChoosingDevice = true
    return [
      ("sending", try transferring([.sample(deviceID: "a", direction: .toDevice, files: 5, name: "holiday at the sea 2026.mov", total: 120_000_000, state: .running, finished: 1, bytes: 34_000_000),
                                    .sample(deviceID: "a", direction: .toDevice, name: "notes.pdf", total: 9, state: .waiting)])),
      ("receiving", try transferring([.sample(deviceID: "a", direction: .fromDevice, name: "IMG_2041.jpg", total: nil, state: .running, bytes: 3_400_000),
                                      .sample(deviceID: "a", direction: .fromDevice, name: "a.jpg", total: 9, state: .done, saved: [URL(filePath: "/tmp/a.jpg")])])),
      ("transfer-failed", try transferring([.sample(deviceID: "a", direction: .toDevice, files: 5, name: "holiday.mov", total: 9, state: .failed(.connectionLost), finished: 2),
                                            .sample(deviceID: "a", direction: .fromDevice, name: "a.jpg", total: 9, state: .failed(.noAccessToDownloads))])),
      ("dropping", dropping),
      ("call-muted", muted),
      ("call-ringing", try model([calling(.ringing, "Ann Example")])),
      ("call-unknown", try model([calling(.ringing, nil)])),
      ("call-talking", try model([calling(.talking, long)])),
      ("ring", ringing),
      ("handed-over", handed),
      ("private", asking),
      ("clipboard-paused", try model([phone(battery: 82)], pasteboard: paused)),
      ("clipboard-denied", refused),
      ("notified", try model([notified(1)])),
      ("notified-many", try model([notified(20)])),
      ("notified-long", try model([notified(1) { $0.title = long + long; $0.appName = long + long; $0.text = String(repeating: "Lorem ipsum ", count: 60) }])),
      ("one-button", try model([notified(1) { $0.actions = ["Mark as read"] }])),
      ("three-buttons", try model([notified(3) { $0.actions = ["Mark as read", "Archive", "Mute for 8 hours"] }])),
      ("long-buttons", try model([notified(1) { $0.actions = [long + long, "Archive", long] }])),
      ("replying", replying),
      ("unsent", unsent),
      ("unsent-offline", lost),
      ("connected", try model([phone(battery: 82)])),
      ("low-two-phones", try model([phone(battery: 9), phone(id: "b", name: "Work phone")])),
      ("choosing", choosing),
      ("connecting", try model([phone(.connecting)])),
      ("not-answering", try model([phone(.disconnected(.notAnswering))])),
      ("denied", try model([phone(.disconnected(.localNetworkDenied))])),
      ("impostor", try model([phone(.disconnected(.identityMismatch))])),
      ("reinstalled", try model([phone(.disconnected(.notAnswering)), phone(.connected, .unpaired, id: "b", reinstallOf: "a")])),
      ("asked", try model([phone(.connected, .requestedByPeer(code: "4F2A 91C7"))])),
      ("asking", try model([phone(.connected, .requested(code: "4F2A 91C7"))])),
      ("adding", adding),
      ("empty-damaged", try model([], damaged: true)),
      ("replacing", replacing),
      ("adding-blocked", offline),
      ("long-names", try model([phone(name: long, battery: 82), phone(id: "b", name: long)])),
      ("offer", try model([phone(battery: 82) { _ in }])),
      ("not-allowed", try model([phone(battery: 82) { $0.remoteInput = true; $0.hasSeenRemoteOffer = true }])),
      ("playing", try model([playing { _ in }])),
      ("paused", try model([playing { $0.isPlaying = false; $0.volume = nil }])),
      ("no-seeking", try model([playing { $0.canSeek = false; $0.canGoPrevious = false }])),
      ("long-title", try model([playing { $0.title = long + long; $0.artist = long; $0.length = .seconds(7300); $0.position = .seconds(3725) }])),
      ("welcome", try model([], welcomed: false)),
    ]
  }

  /// The list of devices by itself, large enough to see its details.
  @Test func drawDeviceList() async throws {
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["IDK_PICTURES"]))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let all = try await states().filter { ["choosing", "connected", "low-two-phones"].contains($0.0) }.map(\.1)
    for (name, dark) in [("light", false), ("dark", true)] {
      let panels = HStack(alignment: .top, spacing: 24) {
        VStack(spacing: 24) {
          ForEach([DeviceType.phone, .tablet, .laptop, .desktop, .tv], id: \.self) { type in
            HStack(spacing: 24) {
              LinkLineView(state: .connected(battery: nil), type: type, battery: 82)
              LinkLineView(state: .brokenNearPhone, type: type)
              LinkLineView(state: .dropping, type: type)
            }
          }
        }
        .padding(18).background(Color(nsColor: .windowBackgroundColor))
        ForEach(all.indices, id: \.self) { PanelView(model: all[$0]).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 14)) }
      }
      try draw(panels.padding(24).background(dark ? Color.black : Color.gray), dark: dark, to: folder.appending(path: "devices-\(name).png"))
    }
  }

  /// The panel in some of the accent colors that macOS has.
  @Test func drawAccents() async throws {
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["IDK_PICTURES"]))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let model = try #require(try await states().first { $0.0 == "sending" }?.1), chosen = Accent.shared.choice
    defer {
      Accent.shared.choice = chosen
      Accent.shared.update()
    }
    for (name, color) in [("own", nil), ("red", NSColor.systemRed), ("yellow", .systemYellow), ("blue", .systemBlue), ("purple", .systemPurple), ("graphite", .systemGray)] {
      Accent.shared.choice = { color }
      Accent.shared.update()
      for dark in [false, true] {
        let panel = PanelView(model: model).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 14)).padding(12).background(dark ? Color.black : Color.gray)
        try draw(panel, dark: dark, to: folder.appending(path: "accent-\(dark ? "dark" : "light")-\(name).png"))
      }
    }
  }

  /// The panel as the website shows it: IDK_WEBSITE=site scripts/test --filter Website
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IDK_WEBSITE"] != nil)) func drawForWebsite() throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["IDK_WEBSITE"]!), chosen = Accent.shared.choice
    defer {
      Accent.shared.choice = chosen
      Accent.shared.update()
    }
    Accent.shared.choice = { .systemPurple }
    Accent.shared.update()
    var device = phone(name: "My phone", battery: 82) { ($0.hasSeenRemoteOffer, $0.readsMessages) = (true, true) }
    var player = PhonePlayer(name: "Music")
    (player.title, player.artist, player.isPlaying, player.canSeek, player.volume) = ("Northern Lights", "The Testers", true, true, 40)
    (player.position, player.positionDate, player.length) = (.seconds(72), .now, .seconds(225))
    device.media = player
    device.signals = [MobileSignal(level: 3, network: "5G")]
    device.notifications = notified(2) { $0.appName = $0.appName == "Signal" ? "Chat" : $0.appName }.notifications
    let model = try model([device])
    for dark in [false, true] {
      try draw(PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)), dark: dark, to: folder.appending(path: "panel-\(dark ? "dark" : "light").png"))
    }
  }

  /// With everything that can go wrong in the settings.
  func troubled() throws -> AppModel {
    let model = try model([phone { $0.remoteInput = true }])
    model.notificationsAllowed = false
    model.macHasBattery = true
    return model
  }

  @Test func draw() async throws {
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["IDK_PICTURES"]))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let states = try await states()
    let controlled = try troubled()
    let connected = try #require(states.first { $0.0 == "connected" }?.1)
    connected.notificationsAllowed = false
    controlled.loadShortcuts = { [Shortcut(id: "1", name: "Lights")] }
    controlled.addCommand(named: "Lock the screen", .lockScreen)
    controlled.addCommand(named: "Evening lights", .shortcut(id: "2"))
    controlled.addCommand(named: "Uptime", .custom(line: "uptime"))
    let draft = try #require(CustomCommandDraft(controlled.commands[2]))
    for (name, dark) in [("light", false), ("dark", true)] {
      let panels = HStack(alignment: .top, spacing: 24) {
        ForEach(0..<6, id: \.self) { column in
          VStack(spacing: 24) {
            ForEach(Array(stride(from: column, to: states.count, by: 6)), id: \.self) { index in
              PanelView(model: states[index].1).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 14))
            }
          }
        }
      }
      try draw(panels.padding(24).background(dark ? Color.black : Color.gray), dark: dark, to: folder.appending(path: "panel-\(name).png"))
      let settings = HStack(spacing: 24) {
        GeneralSettingsView(model: connected).frame(width: 480, height: 440)
        DeviceSettingsView(model: controlled, device: controlled.pairedDevices[0]).frame(width: 480, height: 560)
        CommandsSettingsView(model: controlled).frame(width: 480, height: 560)
        CustomCommandView(model: controlled, draft: draft)
      }
      try draw(settings.background(Color(nsColor: .windowBackgroundColor)), dark: dark, to: folder.appending(path: "settings-\(name).png"))
    }
  }

  /// The window for controlling a phone.
  @Test func drawControl() throws {
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["IDK_PICTURES"]))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    struct NoPointer: PointerHolder { func hold(in area: CGRect?) {}; func letGo() {} }
    let long = String(repeating: "W", count: 40)
    func control(_ device: DeviceSnapshot, steps: Bool = false, _ change: (ControlModel) -> Void = { _ in }) throws -> ControlModel {
      let model = try model([device])
      model.pointer = NoPointer()
      model.controlPhone(device)
      let control = try #require(model.phoneControl)
      control.showsSteps = steps
      change(control)
      return control
    }
    var silent = phone()
    silent.acceptsTyping = false
    let controls = try [
      control(phone(), steps: true), control(phone()), control(phone()) { $0.press(clicks: 1) }, control(phone()) { $0.lock() },
      control(silent), control(phone(name: long)) { $0.lock() }, control(phone(name: long)) { $0.update(nil) },
    ]
    for (name, dark) in [("light", false), ("dark", true)] {
      let windows = LazyVGrid(columns: Array(repeating: GridItem(.fixed(360), spacing: 24), count: 4), spacing: 24) {
        ForEach(controls.indices, id: \.self) { index in
          ControlView(control: controls[index], area: TrackpadArea()).frame(width: 360, height: 320).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10))
        }
      }
      try draw(windows.padding(24).background(dark ? Color.black : Color.gray), dark: dark, to: folder.appending(path: "control-\(name).png"))
    }
  }

  @Test func drawRinging() throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["IDK_PICTURES"]!), model = try model([phone()])
    model.alarm = FakeAlarm()
    model.startRinging(for: "Nothing Phone 2a")
    defer { model.stopRinging() }
    for (name, dark) in [("light", false), ("dark", true)] {
      try draw(RingingView(model: model).background(Color(nsColor: .windowBackgroundColor)), dark: dark, to: folder.appending(path: "ring-\(name).png"))
    }
  }

  private func draw(_ content: some View, dark: Bool, to file: URL) throws {
    let view = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: .now.addingTimeInterval(0.3))
    let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: picture)
    try #require(picture.representation(using: .png, properties: [:])).write(to: file)
  }
}
