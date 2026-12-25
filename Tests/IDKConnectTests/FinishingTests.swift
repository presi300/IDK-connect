import AppKit
import KDEConnectKit
import SimulatedPhone
import Testing
@testable import IDKConnect

@MainActor @Suite(.timeLimit(.minutes(1)))
struct FinishingTests {
  private let app: AppHarness
  private let phone: SimulatedPhone
  private var model: AppModel { app.model }

  init() throws {
    app = try AppHarness()
    phone = try SimulatedPhone()
  }

  private func file(_ name: String) throws -> URL {
    try FileManager.default.createDirectory(at: app.folder, withIntermediateDirectories: true)
    let url = app.folder.appending(path: name)
    try Data([1, 2, 3]).write(to: url)
    return url
  }
  private func name(_ phone: SimulatedPhone) async throws -> String? { try await phone.received("kdeconnect.share.request").string("filename") }

  /// Counts how often the panel opens.
  private func countPanels() -> () -> Int {
    final class Count { var value = 0 }
    let count = Count()
    model.openPanel = { [model] in
      if !model.isPanelOpen { count.value += 1 }
      model.isPanelOpen = true
    }
    return { count.value }
  }

  // MARK: Finder

  @Test func finderSends() async throws {
    try await app.start(phone)
    let panels = countPanels()
    await model.handOver([try file("a.txt")])
    #expect(try await name(phone) == "a.txt" && model.handovers.isEmpty && panels() == 0)
    await app.stop(phone)
  }

  @Test func finderAsksWhichPhone() async throws {
    let other = try SimulatedPhone()
    let identity = await other.identity
    await app.trust.save(TrustedDevice(id: identity.id, name: "Work phone", type: .phone, certificateDER: identity.certificateDER, protocolVersion: 8))
    try await app.start(phone)
    try await app.connect(other)
    let panels = countPanels()
    await model.handOver([try file("a.txt")])
    let handover = try #require(model.handovers.first)
    #expect(handover.state == .asking && panels() == 1 && model.connectedDevices.count == 2)
    let chosen = try #require(model.connectedDevices.first { $0.id == identity.id })
    await model.send(handover, to: chosen)
    #expect(try await name(other) == "a.txt" && model.handovers.isEmpty && model.selectedID == identity.id)
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.share.request", within: .milliseconds(200)) }

    // Only the one that isn't selected is left. It isn't taken without asking.
    model.selectedID = await phone.identity.id
    await phone.disconnect()
    try await app.soon("gone") { model.connectedDevices.count == 1 }
    await model.handOver([try file("b.txt")])
    #expect(model.handovers.first?.state == .asking)
    model.discard(try #require(model.handovers.first))
    #expect(model.handovers.isEmpty)
    await other.stop()
    await app.stop(phone)
  }

  @Test func finderWithoutAPhone() async throws {
    try await app.start(phone)
    await phone.disconnect()
    try await app.soon("gone") { model.connectedDevices.isEmpty }
    let panels = countPanels()
    await model.handOver([try file("a.txt")])
    let phoneName = try app.device.name
    #expect(model.handovers.map(\.state) == [.notSent(phone: phoneName)] && panels() == 1)
    #expect(handoverText(try #require(model.handovers.first)) == "\(phoneName) isn't connected, so nothing was sent.")
    // It has been said that nothing was sent, so nothing goes out later.
    try await app.connect(phone)
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.share.request", within: .milliseconds(300)) }
    await app.stop(phone)
  }

  @Test func finderStartsTheApp() async throws {
    model.patience.connection = .seconds(5)
    let panels = countPanels()
    let files = [try file("a.txt")], service = FinderService()
    let pasteboard = NSPasteboard(name: app.pasteboard.name)
    pasteboard.clearContents()
    pasteboard.writeObjects(files as [NSURL])
    var problem = NSString()
    service.send(pasteboard, userData: "", error: &problem)
    // Another app's use of the pasteboard must not matter by the time there is a model.
    pasteboard.clearContents()
    service.deliver = { [model] files in Task { await model.handOver(files) } }
    try await app.soon("waiting") { model.handovers.map(\.state) == [.waiting] && panels() == 1 }
    try await app.start(phone)
    #expect(try await name(phone) == "a.txt")
    #expect(model.handovers.isEmpty)
    await app.stop(phone)
  }

  @Test func cancelledWhileWaiting() async throws {
    model.patience.connection = .seconds(5)
    let waiting = Task { await model.handOver([try file("a.txt")]) }
    try await app.soon("waiting") { !model.handovers.isEmpty }
    model.discard(try #require(model.handovers.first))
    try await app.start(phone)
    try await waiting.value
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.share.request", within: .milliseconds(300)) }
    #expect(model.handovers.isEmpty)
    await app.stop(phone)
  }

  @Test func infoPlistNamesTheService() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Info.plist")
    let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
    let service = try #require((info["NSServices"] as? [[String: Any]])?.first)
    #expect(service["NSPortName"] as? String == info["CFBundleName"] as? String)
    #expect((service["NSMenuItem"] as? [String: String])?["default"] == "Send to Device with IDK Connect")
    // Without this key, even if it is empty, macOS knows the service but never shows it.
    #expect(service["NSRequiredContext"] as? [String: String] == [:])
    #expect(service["NSSendFileTypes"] as? [String] == ["public.item"])
    #expect(FinderService().responds(to: NSSelectorFromString("\(service["NSMessage"] as? String ?? ""):userData:error:")))
  }

  // MARK: Settings

  @Test func loginItem() {
    let login = app.login
    #expect(!model.opensAtLogin && model.canOpenAtLogin)
    model.opensAtLogin = true
    #expect(model.opensAtLogin && login.state == .on && model.loginProblem == nil)
    // Changed in System Settings while the window is open.
    login.state = .off
    model.checkLoginItem()
    #expect(!model.opensAtLogin)
    login.next = .needsApproval
    model.opensAtLogin = true
    #expect(model.opensAtLogin && model.loginState == .needsApproval)
    login.fails = true
    model.opensAtLogin = false
    #expect(model.opensAtLogin && model.loginProblem != nil, "shows what is, not what was asked for")
    login.fails = false
    model.opensAtLogin = false
    #expect(!model.opensAtLogin && model.loginProblem == nil && login.state == .off)
    login.isInApplications = false
    #expect(!model.canOpenAtLogin)
    // It must still be possible to switch it off.
    login.state = .on
    model.checkLoginItem()
    #expect(model.canOpenAtLogin)
  }

  @Test(arguments: [
    ("/Applications/IDK Connect.app", true), ("/Users/ann/Applications/IDK Connect.app", true), ("/Applications/Tools/IDK Connect.app", true),
    ("/Users/ann/projects/build/IDK Connect.app", false), ("/ApplicationsOld/IDK Connect.app", false), ("/Volumes/Applications/IDK Connect.app", false),
  ])
  func knowsWhereItIs(path: String, isRight: Bool) {
    #expect(MacLoginItem.isInApplications(URL(filePath: path), home: URL(filePath: "/Users/ann")) == isRight)
  }

  @Test func receiveSwitch() async throws {
    try await app.start(phone)
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.share.request"))
    model.setFiles(false, for: try app.device)
    try await app.soon("off") { try !app.device.settings.files }
    // A phone is only told when connecting, so the app ends this connection. A real phone comes back by itself.
    try await app.soon("ended") { model.connectedDevices.isEmpty }
    try await app.connect(phone)
    try await app.soon("told") { await !phone.peerCapabilities.incoming.contains("kdeconnect.share.request") }
    try await app.soon("connected") { model.canShare }
    await model.share(.files([try file("a.txt")]), to: try app.device)
    #expect(try await name(phone) == "a.txt")
    await app.stop(phone)
  }

  @Test func iconMenu() async throws {
    #expect(StatusItem.menuItems(for: model).map(\.title) == ["Send files…", "Settings…", "", "Quit IDK Connect"])
    #expect(StatusItem.menuItems(for: model).first?.isEnabled == false)
    try await app.start(phone)
    #expect(StatusItem.menuItems(for: model).first?.isEnabled == true)
    await app.stop(phone)
  }
}
