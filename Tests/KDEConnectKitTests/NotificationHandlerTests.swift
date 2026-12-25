import Foundation
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

private let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]

private final class FakePresenter: NotificationPresenter {
  enum Call: Equatable { case show(String, hasIcon: Bool), remove([String]) }
  private let state = Mutex((calls: [Call](), shown: [String]()))
  var calls: [Call] { state.withLock { $0.calls } }
  func pretendToShow(_ ids: [String]) { state.withLock { $0.shown = ids } }
  func show(_ notification: PhoneNotification, from device: String) async {
    state.withLock { $0.calls.append(.show(notification.id, hasIcon: notification.icon != nil)) }
  }
  func remove(_ ids: [String], from device: String) async { state.withLock { $0.calls.append(.remove(ids)) } }
  func shown(from device: String) async -> [String] { state.withLock { $0.shown } }
}

/// Icons that arrive only when the test says so.
private final class FakeIcons: Sendable {
  private struct State {
    var waiting: [String: CheckedContinuation<[UInt8], any Error>] = [:]
    var fetched: [String] = [], declined: [String] = []
  }
  private let state = Mutex(State())
  var fetched: [String] { state.withLock { $0.fetched } }
  var declined: [String] { state.withLock { $0.declined } }
  func fetch(_ packet: Packet) async throws -> [UInt8] {
    let id = packet.string("id") ?? ""
    return try await withCheckedThrowingContinuation { continuation in
      state.withLock { state in
        state.fetched.append(id)
        state.waiting[id] = continuation
      }
    }
  }
  func decline(_ packet: Packet) { state.withLock { $0.declined.append(packet.string("id") ?? "") } }
  func finish(_ id: String, with bytes: [UInt8]? = png) {
    let continuation = state.withLock { $0.waiting.removeValue(forKey: id) }
    if let bytes { continuation?.resume(returning: bytes) } else { continuation?.resume(throwing: PayloadError.incomplete) }
  }
  func finishAll() { for id in state.withLock({ Array($0.waiting.keys) }) { finish(id, with: nil) } }
}

@Suite(.timeLimit(.minutes(1)))
final class NotificationHandlerTests {
  private let device = String(repeating: "d", count: 32)
  private let folder = FileManager.default.temporaryDirectory.appending(path: "idk-icons-\(UUID().uuidString)")
  private let store: IconStore
  private let presenter = FakePresenter()
  private let icons = FakeIcons()
  private let clock = ManualClock()
  private let log = Log()
  private let handler: NotificationHandler

  init() {
    store = IconStore(folder: folder)
    handler = NotificationHandler(
      deviceID: device, presenter: presenter, icons: store, clock: clock, now: { Date() },
      fetch: { [icons] in try await icons.fetch($0) }, decline: { [icons] in icons.decline($0) }, onChange: { [log] _, all in log.listed.withLock { $0 = all } })
  }

  /// What the handler has told others.
  private final class Log: Sendable {
    let listed = Mutex<[PhoneNotification]>([])
    let sent = Mutex<[Packet]>([])
  }

  deinit {
    icons.finishAll()
    try? FileManager.default.removeItem(at: folder)
  }

  private var ids: [String] { log.listed.withLock { $0.map(\.id) } }

  private func notification(_ id: String, icon: String? = nil, _ body: [String: JSONValue] = [:]) -> Packet {
    var packet = Packet(type: "kdeconnect.notification", body: ["id": .string(id), "title": .string("Title \(id)"), "text": .string("Text")].merging(body) { $1 })
    if let icon {
      packet.body["payloadHash"] = .string(icon)
      packet.payloadPort = 2000
      packet.payloadSize = 11
    }
    return packet
  }

  private func connect() async { await handler.connected { [log] packet in log.sent.withLock { $0.append(packet) } } }

  /// Moves the clock on in small steps until something has happened.
  private func whileTimePasses(_ what: String, _ condition: () -> Bool) async throws {
    try await eventually(what) {
      clock.advance(by: .milliseconds(100))
      return condition()
    }
  }
  private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

  @Test func asksForTheListOnConnecting() async {
    await connect()
    #expect(log.sent.withLock { $0.map(\.type) } == ["kdeconnect.notification.request"])
    #expect(log.sent.withLock { $0.first?.body } == ["request": .bool(true)])
  }

  @Test func showsNewOnesOnly() async throws {
    await connect()
    await handler.receive(notification("old", ["silent": .bool(true)]))
    await handler.receive(notification("new"))
    try await eventually("shown") { !presenter.calls.isEmpty }
    try await settle()
    #expect(presenter.calls == [.show("new", hasIcon: false)] && ids == ["new", "old"])
  }

  @Test func passesOnAnIconThatIsQuick() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("fetching") { icons.fetched == ["a"] }
    try await settle()
    #expect(presenter.calls.isEmpty)
    icons.finish("a")
    try await eventually("shown") { presenter.calls == [.show("a", hasIcon: true)] }
    #expect(store.url(for: "ab", device: device) != nil && log.listed.withLock { $0.first?.icon } != nil)
  }

  @Test func doesNotWaitLongForAnIcon() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("fetching") { icons.fetched == ["a"] }
    try await whileTimePasses("shown") { !presenter.calls.isEmpty }
    icons.finish("a")
    try await eventually("in the list") { log.listed.withLock { $0.first?.icon } != nil }
    try await settle()
    #expect(presenter.calls == [.show("a", hasIcon: false)], "not twice")
  }

  @Test func declinesCachedIcons() async throws {
    _ = store.save(png, hash: "ab", device: device)
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("shown") { presenter.calls == [.show("a", hasIcon: true)] && icons.declined == ["a"] }
    #expect(icons.fetched.isEmpty)
  }

  /// The phone waits for someone to take what it offers, whatever we think of the packet.
  @Test func declinesIconsItCannotUse() async throws {
    await connect()
    await handler.receive(notification("a", icon: "../x"))
    await handler.receive(notification("", icon: "ab"))
    try await eventually("declined") { icons.declined.count == 2 }
    #expect(icons.fetched.isEmpty)
  }

  @Test func refusesBadIcons() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("fetching") { icons.fetched == ["a"] }
    icons.finish("a", with: Array("<svg>".utf8))
    try await eventually("shown") { presenter.calls == [.show("a", hasIcon: false)] }
    #expect(store.url(for: "ab", device: device) == nil)
    #expect(store.save(png, hash: "../../x", device: device) == nil && store.save(png, hash: "ab", device: "../x") == nil)
  }

  @Test func cancelWinsOverALateIcon() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("fetching") { icons.fetched == ["a"] }
    await handler.receive(notification("a", ["isCancel": .bool(true)]))
    icons.finish("a")
    try await eventually("removed") { presenter.calls == [.remove(["a"])] }
    clock.advance(by: .seconds(2))
    try await settle()
    #expect(presenter.calls == [.remove(["a"])] && ids.isEmpty)
  }

  @Test func oneSlowIconHoldsUpNothing() async throws {
    await connect()
    await handler.receive(notification("slow", icon: "ab"))
    for id in ["1", "2", "3"] { await handler.receive(notification(id)) }
    try await eventually("others shown") { presenter.calls == ["1", "2", "3"].map { .show($0, hasIcon: false) } }
  }

  @Test func floodIsLimited() async throws {
    await connect()
    for number in 0..<200 { await handler.receive(notification("\(number)", icon: String(format: "%04x", number))) }
    try await eventually("the rest shown") { presenter.calls.count == 196 && icons.declined.count == 196 }
    try await eventually("fetching the others") { icons.fetched.count == 4 }
  }

  @Test func removesWhatThePhoneNoLongerHas() async throws {
    presenter.pretendToShow(["a", "b", "c"])
    await connect()
    await handler.receive(notification("b", ["silent": .bool(true)]))
    try await settle()
    #expect(presenter.calls.isEmpty)
    try await whileTimePasses("cleaned up") { !presenter.calls.isEmpty }
    #expect(presenter.calls == [.remove(["a", "c"])] && ids == ["b"])
  }

  @Test func reconnectingDropsStaleRows() async throws {
    await connect()
    for id in ["a", "b"] { await handler.receive(notification(id, ["silent": .bool(true)])) }
    await connect()
    await handler.receive(notification("b", ["silent": .bool(true)]))
    try await whileTimePasses("cleaned up") { ids == ["b"] }
  }

  @Test func keepsBannersOnDisconnect() async throws {
    presenter.pretendToShow(["a"])
    await connect()
    await handler.disconnected()
    clock.advance(by: .seconds(20))
    try await settle()
    #expect(presenter.calls.isEmpty)
  }

  /// It has arrived, so the user should see it.
  @Test func disconnectingShowsWhatWaitsForAnIcon() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    await handler.disconnected()
    try await eventually("shown") { presenter.calls == [.show("a", hasIcon: false)] }
  }

  @Test func iconsAfterTheEndAreIgnored() async throws {
    await connect()
    await handler.receive(notification("a", icon: "ab"))
    try await eventually("fetching") { icons.fetched == ["a"] }
    await handler.disconnected()
    log.listed.withLock { $0 = [] }
    icons.finish("a")
    try await settle()
    #expect(store.url(for: "ab", device: device) == nil && ids.isEmpty)
  }

  @Test func dismissedOnTheMac() async throws {
    await connect()
    await handler.receive(notification("a"))
    await handler.dismissed("a")
    try await eventually("removed") { presenter.calls == [.show("a", hasIcon: false), .remove(["a"])] }
    #expect(ids.isEmpty)
  }

  @Test func oldSettingsFilesStillLoad() throws {
    let settings = try JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"lowBatteryAlert":false}"#.utf8))
    #expect(settings.notifications && settings.clipboard && !settings.lowBatteryAlert)
    var off = DeviceSettings()
    (off.notifications, off.clipboard) = (false, false)
    #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(off)) == off)
  }

  @Test func dismissAndReplyPackets() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let presenter = presenter, store = store, icons = icons
    let boxed = ManagerBox()
    let harness = try await Harness(paired: [trusted(await phone.identity)], handlers: { context in
      [NotificationHandler(
        deviceID: context.id, presenter: presenter, icons: store, clock: ContinuousClock(), now: { Date() },
        fetch: { [boxed] in try await boxed.manager!.fetchPayload(of: $0, from: context.id, limit: 1000) }, decline: { icons.decline($0) },
        onChange: { [boxed] in await boxed.manager?.updateNotifications($1, for: context.id, from: $0) })]
    })
    boxed.manager = harness.manager
    await #expect(throws: ManagerError.notConnected) { try await harness.manager.dismiss("a", on: id) }
    await #expect(throws: ManagerError.notConnected) { try await harness.manager.reply("Hi", to: "r", on: id) }
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    #expect(try await phone.received("kdeconnect.notification.request").body == ["request": .bool(true)])

    // A stalled icon must not hold up what comes after it.
    var stalled = notification("stalled")
    stalled.body["payloadHash"] = .string("ab")
    try await phone.send(stalled, payload: png, fault: .stall)
    var good = notification("a")
    good.body["payloadHash"] = .string("cd")
    try await phone.send(good, payload: png)
    try await harness.waitFor("listed", id) { $0.notifications.map(\.id) == ["a", "stalled"] && $0.notifications.first?.icon != nil }

    try await harness.manager.dismiss("a", on: id)
    #expect(try await phone.received("kdeconnect.notification.request").body == ["cancel": .string("a")])
    try await harness.waitFor("gone", id) { $0.notifications.map(\.id) == ["stalled"] }
    try await harness.manager.reply("Hi 👋", to: "r1", on: id)
    #expect(try await phone.received("kdeconnect.notification.reply").body == ["requestReplyId": .string("r1"), "message": .string("Hi 👋")])
    // One that belongs to an earlier connection has nothing to say.
    let stranger = NotificationHandler(deviceID: id, presenter: presenter, icons: store, clock: clock, now: { Date() }, fetch: { _ in [] }, decline: { _ in }, onChange: { _, _ in })
    await harness.manager.updateNotifications([], for: id, from: stranger)
    try await settle()
    #expect(harness.device(id)?.notifications.map(\.id) == ["stalled"])
    await phone.disconnect()
    try await harness.waitFor("cleared", id) { $0.connection != .connected && $0.notifications.isEmpty }
    await harness.manager.stop()
    await phone.stop()
  }

  private final class ManagerBox: Sendable {
    private let state = Mutex<ConnectionManager?>(nil)
    var manager: ConnectionManager? { get { state.withLock { $0 } } set { state.withLock { $0 = newValue } } }
  }
}
