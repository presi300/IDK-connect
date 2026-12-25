import Foundation
import KDEConnectKit
import Testing
@testable import IDKConnect

private actor RecordingNotifier: UserNotifier {
  private(set) var titles: [String] = []
  func notify(title: String, body: String, id: String) { titles.append(title) }
}

@MainActor
struct AppModelTests {
  private let notifier = RecordingNotifier()
  private let defaults: UserDefaults
  private let manager: ConnectionManager

  init() throws {
    let suite = "idkconnect-tests-\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: suite))
    // Never started, so nothing here touches the network.
    manager = ConnectionManager(
      identity: try .generate(name: "Mac", type: .laptop, now: .now), trust: MemoryTrustStore(), discovery: LANDiscovery(),
      listener: LinkListener(), clock: ContinuousClock(), now: { Date() }, log: ConnectionLog(), handlers: { _, _ in [] })
  }

  private func model(recoveredFrom: URL? = nil) -> AppModel {
    AppModel(manager: manager, notifier: notifier, defaults: defaults, recoveredFrom: recoveredFrom)
  }

  private func device(_ id: String, _ pairing: PairingState = .paired, connection: ConnectionState = .connected) -> DeviceSnapshot {
    DeviceSnapshot(id: id, name: "Phone \(id)", type: .phone, connection: connection, pairing: pairing)
  }

  private func snapshot(_ devices: DeviceSnapshot...) -> ManagerSnapshot { ManagerSnapshot(devices: devices, nextAttempt: nil) }

  @Test func separatesPairedAndNew() {
    let model = model()
    model.show(snapshot(device("a"), device("b", .unpaired), device("c", .requested(code: "1"))))
    #expect(model.pairedDevices.map(\.id) == ["a"])
    #expect(model.newDevices.map(\.id) == ["b", "c"])
  }

  @Test func remembersSelection() {
    let first = model()
    first.show(snapshot(device("a"), device("b")))
    #expect(first.selected?.id == "a")
    first.selectedID = "b"
    let second = model()
    second.show(snapshot(device("a"), device("b")))
    #expect(second.selected?.id == "b")
  }

  @Test func fallsBackWhenSelectedDeviceIsUnpaired() {
    let model = model()
    model.show(snapshot(device("a"), device("b")))
    model.selectedID = "b"
    model.show(snapshot(device("a"), device("b", .unpaired)))
    #expect(model.selected?.id == "a")
    model.show(snapshot(device("b", .unpaired)))
    #expect(model.selected == nil)
  }

  @Test func incomingRequestWinsOverSelection() {
    let model = model()
    model.show(snapshot(device("a"), device("b", .requestedByPeer(code: "1234 5678"))))
    model.selectedID = "a"
    #expect(model.incomingRequest?.id == "b")
    #expect(model.selected?.id == "b")
    model.show(snapshot(device("a")))
    #expect(model.incomingRequest == nil)
    #expect(model.selected?.id == "a")
  }

  @Test func pairingRequestNotifiesOnce() async throws {
    let model = model()
    let asking = snapshot(device("b", .requestedByPeer(code: "1")))
    await model.show(asking)?.value
    await model.show(asking)?.value
    #expect(await notifier.titles == ["Phone b wants to pair"])
    await model.show(snapshot(device("b", .unpaired)))?.value
    await model.show(snapshot(device("b", .requestedByPeer(code: "2"))))?.value
    #expect(await notifier.titles.count == 2)
  }

  @Test func noNotificationWhileThePanelIsOpen() async {
    let model = model()
    model.isPanelOpen = true
    await model.show(snapshot(device("b", .requestedByPeer(code: "1"))))?.value
    #expect(await notifier.titles.isEmpty)
  }

  @Test func badgeWhenNotificationsDenied() {
    let model = model()
    model.show(snapshot(device("b", .requestedByPeer(code: "1"))))
    #expect(!model.needsBadge)
    model.notificationsDenied = true
    #expect(model.needsBadge)
    model.show(snapshot(device("b", .unpaired)))
    #expect(!model.needsBadge)
  }

  @Test func noticeWhenPairedDevicesWereDamaged() {
    #expect(model().startupNotice == nil)
    let model = model(recoveredFrom: URL(filePath: "/tmp/devices-damaged.json"))
    #expect(model.startupNotice == "Your paired devices couldn't be read, so you'll need to pair again. A copy of the old file was kept.")
    model.dismissStartupNotice()
    #expect(model.startupNotice == nil)
  }

  // MARK: Which screen

  @Test func welcomeComesFirstAndOnce() async {
    let first = model()
    first.show(snapshot(device("a")))
    #expect(first.screen == .welcome)
    var starts = 0
    first.onWelcomeFinished = { starts += 1 }
    first.finishWelcome()
    #expect(starts == 1)
    #expect(first.screen == .device(device("a")))
    #expect(model().screen == .addDevice)
  }

  @Test func pairingComesBeforeEverythingElse() {
    let model = welcomed()
    model.isAddingDevice = true
    let asked = device("b", .requested(code: "1"))
    model.show(snapshot(device("a"), asked))
    #expect(model.screen == .pairing(asked))
    let asking = device("c", .requestedByPeer(code: "2"))
    model.show(snapshot(device("a"), asked, asking))
    #expect(model.screen == .pairing(asking))
  }

  @Test func showsTheNewDeviceAfterPairing() {
    let model = welcomed()
    model.isAddingDevice = true
    model.show(snapshot(device("a"), device("b", .requested(code: "1"))))
    model.show(snapshot(device("a"), device("b")))
    #expect(!model.isAddingDevice)
    #expect(model.screen == .device(device("b")))
  }

  @Test func looksForNewDevicesOnlyWhileShowingThem() {
    let model = welcomed()
    #expect(!model.wantsNewDevices)
    model.isPanelOpen = true
    #expect(model.wantsNewDevices)
    model.show(snapshot(device("a")))
    #expect(!model.wantsNewDevices)
    model.isAddingDevice = true
    #expect(model.wantsNewDevices)
    // Closing the panel to look at the phone must not end the pairing.
    model.show(snapshot(device("a"), device("b", .requested(code: "1"))))
    model.isPanelOpen = false
    #expect(model.wantsNewDevices)
    model.show(snapshot(device("a")))
    #expect(!model.wantsNewDevices)
  }

  @Test func closingThePanelLeavesAddDevice() {
    let model = welcomed()
    model.show(snapshot(device("a")))
    model.isPanelOpen = true
    model.isAddingDevice = true
    model.isPanelOpen = false
    #expect(!model.isAddingDevice)
  }

  // MARK: Settings

  @Test func remembersAddressesAndVisibility() async {
    let first = model()
    #expect(first.isVisible)
    #expect(await first.addAddress(" 192.0.2.7 "))
    #expect(await first.addAddress("192.0.2.7"))
    #expect(await !first.addAddress("300.1.1.1"))
    first.isVisible = false
    let second = model()
    #expect(second.savedAddresses == ["192.0.2.7"])
    #expect(!second.isVisible)
    await second.removeAddress("192.0.2.7")
    #expect(model().savedAddresses.isEmpty)
  }

  private func welcomed() -> AppModel {
    let model = model()
    model.finishWelcome()
    return model
  }
}
