import AppKit
import KDEConnectKit
import SimulatedPhone
import SwiftUI
import Testing
@testable import IDKConnect

/// A view in a window that never comes on screen.
@MainActor final class Hosted {
  let window: NSWindow
  private let view: NSView

  init(_ content: some View, size: NSSize? = nil) async throws {
    // SwiftUI describes its views only when something like VoiceOver asks.
    NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
    let hosting = NSHostingView(rootView: content)
    view = hosting
    window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? hosting.fittingSize), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    try await settle()
  }

  /// Gives way to other tests while waiting. Many of them need the main thread too.
  func settle() async throws {
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    view.layoutSubtreeIfNeeded()
  }

  var height: CGFloat { view.fittingSize.height }

  struct Element { let role, name, value: String; var text: String { "\(name) \(value)" } }

  var elements: [Element] {
    func text(_ element: NSObject, _ key: String) -> String {
      element.responds(to: NSSelectorFromString(key)) ? element.value(forKey: key) as? String ?? "" : ""
    }
    func walk(_ any: Any, _ depth: Int) -> [Element] {
      guard depth < 60, let element = any as? NSObject else { return [] }
      // In a form, the text beside a control is its name.
      let beside = element.responds(to: NSSelectorFromString("accessibilityTitleUIElement")) ? element.value(forKey: "accessibilityTitleUIElement") as? NSObject : nil
      let names = [text(element, "accessibilityLabel"), text(element, "accessibilityTitle")] + (beside.map { [text($0, "accessibilityLabel"), text($0, "accessibilityValue")] } ?? [])
      let name = names.first { !$0.isEmpty } ?? ""
      // macOS makes the scroll bars.
      guard text(element, "accessibilityRole") != "AXScrollBar" else { return [] }
      let children = element.responds(to: NSSelectorFromString("accessibilityChildren")) ? element.value(forKey: "accessibilityChildren") as? [Any] ?? [] : []
      return [Element(role: text(element, "accessibilityRole"), name: name, value: text(element, "accessibilityValue"))] + children.flatMap { walk($0, depth + 1) }
    }
    return walk(view, 0)
  }
}

@MainActor @Suite(.timeLimit(.minutes(2)))
struct AccessibilityTests {
  private static let controls: Set<String> = ["AXButton", "AXTextField", "AXTextArea", "AXSlider", "AXCheckBox", "AXSwitch", "AXPopUpButton", "AXMenuButton", "AXImage", "AXProgressIndicator", "AXBusyIndicator"]

  // MARK: Names

  @Test func everythingHasAName() async throws {
    let pictures = PanelPictures()
    var all: [(String, Hosted)] = []
    for (name, model) in try await pictures.states() { all.append((name, try await Hosted(PanelView(model: model)))) }
    let troubled = try pictures.troubled()
    all.append(("general settings", try await Hosted(GeneralSettingsView(model: troubled), size: NSSize(width: 480, height: 1200))))
    all.append(("device settings", try await Hosted(DeviceSettingsView(model: troubled, device: troubled.pairedDevices[0]), size: NSSize(width: 480, height: 1200))))
    troubled.loadShortcuts = { [Shortcut(id: "1", name: "Lights")] }
    troubled.addCommand(named: "Lock", .lockScreen)
    troubled.addCommand(named: "Uptime", .custom(line: "uptime"))
    all.append(("commands", try await Hosted(CommandsSettingsView(model: troubled), size: NSSize(width: 480, height: 600))))
    all.append(("custom command", try await Hosted(CustomCommandView(model: troubled, draft: CustomCommandDraft()))))
    var count = 0
    for (screen, hosted) in all {
      let controls = hosted.elements.filter { Self.controls.contains($0.role) }
      #expect(controls.contains { $0.role == "AXButton" }, "\(screen) has no buttons, so its tree wasn't read")
      for control in controls where control.name.isEmpty { Issue.record("\(screen): \(control.role) without a name") }
      count += controls.count
    }
    print("checked \(count) controls on \(all.count) screens")
  }

  // MARK: Contrast

  private func luminance(_ color: NSColor) -> Double {
    func part(_ value: CGFloat) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    return 0.2126 * part(color.redComponent) + 0.7152 * part(color.greenComponent) + 0.0722 * part(color.blueComponent)
  }

  private func contrast(_ text: Color, on background: NSColor, dark: Bool) throws -> Double {
    var result = 0.0
    try #require(NSAppearance(named: dark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
      let back = background.usingColorSpace(.sRGB)!, front = NSColor(text).usingColorSpace(.sRGB)!
      let seen = back.blended(withFraction: front.alphaComponent, of: front.withAlphaComponent(1))!
      let (a, b) = (luminance(seen), luminance(back))
      result = (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    return result
  }

  @Test(arguments: [false, true]) func contrast(dark: Bool) throws {
    // The panel is slightly see-through, so what is behind it shifts its color a little.
    let backgrounds: [NSColor] = dark ? [.windowBackgroundColor, NSColor(white: 0.2, alpha: 1)] : [.windowBackgroundColor, NSColor(white: 0.94, alpha: 1)]
    for background in backgrounds {
      for (name, color, least) in [("primary", Color.primary, 4.5), ("quiet", .quiet, 4.5), ("link", .link, 4.5), ("warning sign", .warning, 3)] {
        let value = try contrast(color, on: background, dark: dark)
        #expect(value >= least, "\(name) on \(background)")
      }
    }
    #expect(try contrast(.onLink, on: NSColor(.link), dark: dark) >= 4.5)
  }

  // MARK: Long lists

  private func phone(notifications count: Int) throws -> DeviceSnapshot {
    let icon = FileManager.default.temporaryDirectory.appending(path: "idk-icon-test.png")
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: icon)
    var device = DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired)
    device.settings.hasSeenRemoteOffer = true
    device.notifications = (0..<count).map { number in
      var notification = PhoneNotification(id: "\(number)", arrived: .now)
      (notification.appName, notification.title, notification.text) = ("Chat", "Number \(number)", "Hello")
      (notification.replyID, notification.icon) = ("r\(number)", icon)
      return notification
    }
    return device
  }

  private func model(_ devices: [DeviceSnapshot]) throws -> AppModel {
    let model = try AppHarness().model
    model.show(ManagerSnapshot(devices: devices, nextAttempt: nil))
    return model
  }

  @Test func longLists() async throws {
    let model = try model([try phone(notifications: 100)]), icons = IconImages.shared
    let before = (icons.lookups, icons.loads)
    let hosted = try await Hosted(PanelView(model: model))
    let drawn = icons.lookups - before.0
    #expect(drawn > 3 && drawn < 60, "only what is visible")
    #expect(icons.loads - before.1 <= 1, "all rows have the same icon")
    #expect(hosted.height < 700)

    let banner = BannerID(device: "a", notification: "0")
    model.drafts[banner] = ""
    try await hosted.settle()
    let opened = icons.lookups
    for text in ["H", "He", "Hel", "Hell", "Hello"] {
      model.drafts[banner] = text
      try await hosted.settle()
    }
    #expect(icons.lookups - opened <= 1, "typing draws no other row")
    #expect(model.drafts[banner] == "Hello")
  }

  @Test(arguments: [1, 3, 9]) func shortListsAreAsTallAsTheyNeed(count: Int) async throws {
    let height = try await Hosted(PanelView(model: model([phone(notifications: count)]))).height
    let less = try await Hosted(PanelView(model: model([phone(notifications: count - 1)]))).height
    if count == 9 { #expect(height - less < 60) } else { #expect(height > less + 30) }
  }

  @Test func longAddDeviceList() async throws {
    let model = try model((0..<30).map { DeviceSnapshot(id: "\($0)", name: "Device \($0)", type: .phone, connection: .connected, pairing: .unpaired) })
    let hosted = try await Hosted(PanelView(model: model))
    #expect(hosted.height < 700)
    let names = hosted.elements.map(\.name)
    #expect(names.contains("Pair with Device 0") && names.contains("Use IP address…"))
  }

  // MARK: Keyboard

  private func event(_ key: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                  characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
  }

  @Test func escapeClosesThePanel() async throws {
    let model = try model([try phone(notifications: 1)])
    var closed = 0
    model.closePanel = { closed += 1 }
    let hosted = try await Hosted(PanelView(model: model))
    // Straight to this window. Nothing is typed on the Mac.
    hosted.window.sendEvent(try event("\u{1B}", 53, in: hosted.window))
    try await hosted.settle()
    #expect(closed == 1)
  }

  @Test func returnNeverPairs() async throws {
    let device = DeviceSnapshot(id: "b", name: "Phone", type: .phone, connection: .connected, pairing: .requestedByPeer(code: "4F2A 91C7"))
    let model = try model([device])
    let hosted = try await Hosted(PanelView(model: model))
    // "Pair" can be pressed after 0.7 s.
    try await Task.sleep(for: .seconds(1))
    #expect(hosted.elements.contains { $0.name == "Pair" })
    #expect(hosted.window.defaultButtonCell == nil)
    // Says whether any button took it, as one does for Esc.
    let view = try #require(hosted.window.contentView)
    #expect(try view.performKeyEquivalent(with: event("\u{1B}", 53, in: hosted.window)))
    #expect(try !view.performKeyEquivalent(with: event("\r", 36, in: hosted.window)))
  }

  @Test func commandCommaOpensSettings() throws {
    let item = try #require(mainMenu().items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "," })
    #expect(item.title == "Settings…" && AppDelegate.instancesRespond(to: item.action))
  }

  // MARK: Announcements

  @Test func announcements() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone(), model = app.model
    var said: [String] = []
    model.announce = { said.append($0) }
    try await app.start(phone)
    let name = try app.device.name
    #expect(said.isEmpty, "the panel is closed")
    model.isPanelOpen = true
    await phone.disconnect()
    try await app.soon("gone") { said == ["\(name) disconnected"] }
    try await app.connect(phone)
    #expect(said == ["\(name) disconnected", "Connected to \(name)"])
    said = []

    await model.share(.link(URL(string: "https://example.com")!), to: try app.device)
    _ = try await phone.received("kdeconnect.share.request")
    #expect(said == ["Link sent"])
    said = []

    try FileManager.default.createDirectory(at: app.folder, withIntermediateDirectories: true)
    let file = app.folder.appending(path: "a.txt")
    try Data([1]).write(to: file)
    await model.share(.files([file]), to: try app.device)
    _ = try await phone.fetch(try await phone.received("kdeconnect.share.request"))
    try await app.soon("sent") { said == ["Sent a.txt"] }
    said = []
    await model.share(.files([file]), to: try app.device)
    try await app.soon("not fetched") { said == ["a.txt wasn't sent. Your device didn't fetch the file."] }
    said = []

    try await phone.send(Packet(type: "kdeconnect.notification", body: ["id": .string("n"), "appName": .string("Chat"), "title": .string("Ann"), "text": .string("Hi"), "isClearable": .bool(true), "requestReplyId": .string("r")]))
    try await app.soon("notified") { try !app.device.notifications.isEmpty }
    #expect(await model.reply("Hello", to: try app.device.notifications[0], on: try app.device))
    #expect(said == ["Reply sent"])
    said = []
    let (notification, device) = (try app.device.notifications[0], try app.device)
    await phone.disconnect()
    try await app.soon("gone") { !said.isEmpty }
    said = []
    #expect(await !model.reply("Hello", to: notification, on: device))
    #expect(said.count == 1 && said[0].hasPrefix("Your reply to Ann"))
    await app.stop(phone)
  }
}
