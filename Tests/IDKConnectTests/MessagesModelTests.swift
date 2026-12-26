import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

private let base: Int64 = 1_700_000_000_123
private func message(_ id: Int64, in conversation: Int64 = 7, at time: Int64, type: Int64 = 1, unread: Bool = false, from address: String = "+359888123456", _ text: String = "Hello") -> TextMessage {
  TextMessage.all(in: Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .array([.object([
    "_id": .int(id), "thread_id": .int(conversation), "date": .int(time), "type": .int(type), "read": .int(unread ? 0 : 1), "sub_id": .int(2), "body": .string(text),
    "addresses": .array([.object(["address": .string(address)])])])])]))[0]
}

/// The model alone, with a line that answers as the test says.
@MainActor private final class Bench {
  struct Sent: Equatable { let text, address: String; let sim: Int64? }
  let sent = Mutex<[Sent]>([])
  let pages = Mutex<[Int64: [TextMessage]]>([:])
  let asked = Mutex<[Int64]>([])
  let error = Mutex<(any Error)?>(nil)
  var model: MessagesModel!

  init() {
    model = MessagesModel(deviceID: "a", deviceName: "Phone") { [self] text, address, sim in
      if let error = error.withLock({ $0 }) { throw error }
      sent.withLock { $0.append(.init(text: text, address: address, sim: sim)) }
    }
    model.times = .init(confirm: .milliseconds(400), recheck: [.milliseconds(50), .milliseconds(100), .milliseconds(200)])
  }
  func connect() {
    model.connected(MessagesLine(page: { [self] id, before in
      asked.withLock { $0.append(id) }
      guard let page = pages.withLock({ $0[id] }) else { throw MessagesError.silent }
      return page.filter { $0.id.time <= before ?? .max }
    }, file: { _ in [] }, askAgain: {}))
  }
  func soon(_ what: Comment, _ condition: () -> Bool) async throws {
    for _ in 0..<300 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
    try #require(Bool(false), what)
  }
  /// Two conversations, the first one open.
  func open() async throws {
    pages.withLock { $0 = [7: [message(1, at: base)], 8: [message(1, in: 8, at: base + 5, from: "+359888000000")]] }
    connect()
    model.handle(.messages([message(1, at: base), message(1, in: 8, at: base + 5, from: "+359888000000")]))
    model.handle(.listEnded)
    model.select(.conversation(7))
    try await soon("loaded") { model.canWrite(to: .conversation(7)) }
  }
  var states: [MessageStore.OutgoingState] { model.store.outgoing.map(\.state) }
}

@MainActor @Suite struct MessagesModelTests {
  private let bench = Bench()
  private var model: MessagesModel { bench.model }
  private let seven = MessageStore.Target.conversation(7), eight = MessageStore.Target.conversation(8)

  @Test func whatIsMissing() {
    #expect(model.guide == .away(device: "Phone"))
    bench.connect()
    #expect(model.guide == .asking)
    model.handle(.silent)
    #expect(model.guide == .silent(device: "Phone"))
    #expect(model.guide?.line == "Phone sent no messages. If it has some, allow KDE Connect to read them there." && model.guide?.canTryAgain == true)
    model.tryAgain()
    #expect(model.guide == .asking)
    model.handle(.contactsSilent)
    model.handle(.messages([message(1, at: base)]))
    #expect(model.guide == .contactsMissing(device: "Phone"))
    #expect(model.guide?.line == "Names are missing. Allow KDE Connect to share contacts on Phone.")
    model.handle(.contacts([:]))
    #expect(model.guide == nil)
    model.handle(.stopped)
    #expect(model.guide?.line == "Phone isn't connected." && model.store.conversations.count == 1)
  }

  @Test func namesInTitles() throws {
    model.handle(.messages([message(1, at: base)]))
    let conversation = try #require(model.store.conversations.first)
    #expect(model.title(of: conversation) == "+359888123456")
    model.handle(.contacts(["1": try #require(ContactCard("FN:Ann\r\nTEL:0888 123 456"))]))
    #expect(model.title(of: conversation) == "Ann")
  }

  @Test func draftsStayWhereTheyWereTyped() async throws {
    try await bench.open()
    model.setDraft("for seven", for: seven)
    model.select(eight)
    model.setDraft("for eight", for: eight)
    // The order changes, the choice doesn't.
    model.handle(.messages([message(2, at: base + 100)]))
    #expect(model.store.conversations.map(\.id) == [7, 8] && model.selection == eight)
    try await bench.soon("loaded") { model.canWrite(to: eight) }
    model.sendDraft(to: seven)
    try await bench.soon("sent") { !bench.sent.withLock { $0.isEmpty } }
    #expect(bench.sent.withLock { $0 } == [.init(text: "for seven", address: "+359888123456", sim: 2)])
    #expect(model.drafts == [eight: "for eight"])
  }

  @Test func returnTwiceSendsOnce() async throws {
    try await bench.open()
    model.setDraft("Hi", for: seven)
    model.sendDraft(to: seven)
    model.sendDraft(to: seven)
    model.setDraft("next", for: seven)
    try await bench.soon("sent") { !bench.sent.withLock { $0.isEmpty } }
    try await Task.sleep(for: .milliseconds(50))
    #expect(bench.sent.withLock { $0.count } == 1)
    #expect(model.drafts[seven] == "next")
  }

  @Test func nothingIsSentWithoutAConnection() async throws {
    try await bench.open()
    model.handle(.stopped)
    model.setDraft("Hi", for: seven)
    model.sendDraft(to: seven)
    #expect(model.drafts[seven] == "Hi" && model.store.outgoing.isEmpty)
    bench.connect()
    try await Task.sleep(for: .milliseconds(100))
    #expect(bench.sent.withLock { $0.isEmpty })
  }

  @Test func howSendingFails() async throws {
    try await bench.open()
    bench.error.withLock { $0 = ManagerError.notConnected }
    model.setDraft("a", for: seven)
    model.sendDraft(to: seven)
    try await bench.soon("not sent") { bench.states == [.notSent] }
    bench.error.withLock { $0 = ManagerError.notConfirmed }
    model.setDraft("b", for: seven)
    model.sendDraft(to: seven)
    try await bench.soon("unsure") { bench.states == [.notSent, .unconfirmed] }
    #expect(model.hasProblem(seven) && !model.hasProblem(eight))
    // Only the user sends it again.
    bench.error.withLock { $0 = nil }
    model.sendAgain(model.store.outgoing[0].id)
    try await bench.soon("sent") { bench.sent.withLock { $0.map(\.text) } == ["a"] }
    #expect(bench.states == [.unconfirmed, .sending])
  }

  @Test func aBreakIsNotAReasonToSendAgain() async throws {
    try await bench.open()
    model.setDraft("Hi", for: seven)
    model.sendDraft(to: seven)
    try await bench.soon("sent") { bench.sent.withLock { $0.count } == 1 }
    model.handle(.stopped)
    #expect(bench.states == [.unconfirmed])
    bench.connect()
    model.handle(.listEnded)
    try await Task.sleep(for: .milliseconds(600))
    #expect(bench.sent.withLock { $0.count } == 1)
    #expect(bench.states == [.unconfirmed])
  }

  @Test func tooLongWithoutASign() async throws {
    try await bench.open()
    model.setDraft("Hi", for: seven)
    model.sendDraft(to: seven)
    #expect(bench.states == [.sending])
    try await bench.soon("unsure") { bench.states == [.unconfirmed] }
    #expect(bench.sent.withLock { $0.count } == 1)
  }

  @Test func asksHowItEnded() async throws {
    try await bench.open()
    model.setDraft("Hi", for: seven)
    model.sendDraft(to: seven)
    let time = Packet.currentID()
    model.handle(.messages([message(5, at: time, type: 4, "Hi")]))
    #expect(model.store.outgoing.map(\.isOnDevice) == [true])
    bench.pages.withLock { $0[7] = [message(5, at: time, type: 2, "Hi"), message(1, at: base)] }
    try await bench.soon("confirmed") { bench.states.isEmpty }
    #expect(model.store.conversation(7)?.messages.count == 2)
  }

  @Test func aNewConversation() async throws {
    try await bench.open()
    model.startNew(to: "0888 999 999 ")
    let target = MessageStore.Target.number("0888 999 999")
    #expect(model.selection == target && model.canWrite(to: target))
    model.setDraft("Hi", for: target)
    model.sendDraft(to: target)
    #expect(model.newNumbers == ["0888 999 999"])
    model.setDraft("more", for: target)
    let new = message(1, in: 20, at: Packet.currentID(), type: 2, from: "+359888999999", "Hi")
    bench.pages.withLock { $0[20] = [new] }
    model.handle(.messages([new]))
    try await bench.soon("loaded") { model.selection == .conversation(20) }
    #expect(model.drafts == [.conversation(20): "more"] && model.newNumbers.isEmpty)
  }
  /// The first message to a new number is confirmed while the user writes to someone else, or looks at something else.
  @Test func confirmedWhileWritingToSomeoneElse() async throws {
    try await bench.open()
    let target = MessageStore.Target.number("0888999999"), new = message(1, in: 20, at: Packet.currentID(), type: 2, from: "0888999999", "Hi")
    model.startNew(to: "0888999999")
    model.setDraft("Hi", for: target)
    model.sendDraft(to: target)
    model.setDraft("more", for: target)
    model.setDraft("from before", for: .conversation(20))
    model.isWritingNew = true
    let place = model.place
    bench.pages.withLock { $0[20] = [new] }
    model.handle(.messages([new]))
    try await bench.soon("moved") { model.selection == .conversation(20) }
    #expect(model.isWritingNew && model.place == place)
    #expect(model.drafts == [.conversation(20): "from before\nmore"], "nothing typed is lost")
  }
  @Test func onlyWhatIsSeenIsRead() async throws {
    try await bench.open()
    model.isInFront = true
    model.isWritingNew = true
    model.handle(.messages([message(2, at: base + 100, unread: true)]))
    #expect(model.store.conversation(7)?.isUnread == true)
    model.isWritingNew = false
    #expect(model.store.conversation(7)?.isUnread == false)
  }
  @Test func theUserIsSomewhereElseByThen() async throws {
    try await bench.open()
    model.startNew(to: "0888999999")
    model.setDraft("Hi", for: .number("0888999999"))
    model.sendDraft(to: .number("0888999999"))
    model.select(eight)
    model.handle(.messages([message(1, in: 20, at: Packet.currentID(), type: 2, from: "0888999999", "Hi")]))
    #expect(model.selection == eight)
  }
  @Test func aNumberThatIsKnown() async throws {
    try await bench.open()
    model.startNew(to: "00359 888-000-000")
    #expect(model.selection == eight)
    // Probably the same, but not written the same.
    model.startNew(to: "0888000000")
    #expect(model.selection == .number("0888000000"))
    model.startNew(to: "Bank")
    #expect(model.selection == .number("0888000000"))
  }

  @Test func unread() async throws {
    try await bench.open()
    model.handle(.messages([message(2, at: base + 100, unread: true)]))
    #expect(model.store.conversation(7)?.isUnread == true)
    model.isInFront = true
    #expect(model.store.conversation(7)?.isUnread == false)
    model.handle(.messages([message(3, at: base + 200, unread: true)]))
    #expect(model.store.conversation(7)?.isUnread == false)
  }

  @Test func noAnswerForAPage() async throws {
    bench.connect()
    model.handle(.messages([message(1, at: base)]))
    model.select(seven)
    try await bench.soon("failed") { model.failedPage == 7 }
    #expect(!model.isLoading)
    bench.pages.withLock { $0[7] = [message(1, at: base)] }
    model.load()
    try await bench.soon("loaded") { model.failedPage == nil && model.canWrite(to: seven) }
  }
}

@MainActor @Suite struct MessagesInTheAppTests {
  private let app: AppHarness
  init() throws { app = try AppHarness() }
  private func phone(contacts: Bool = true) throws -> SimulatedPhone {
    var faults = Faults()
    faults.incoming = SimulatedMessages.abilities.union(contacts ? SimulatedMessages.contactAbilities : [])
    return try SimulatedPhone(name: "Phone", faults: faults)
  }
  private var on: DeviceSettings { var settings = DeviceSettings(); settings.readsMessages = true; return settings }

  @Test func theSetting() throws {
    #expect(!DeviceSettings().readsMessages)
    #expect(try !JSONDecoder().decode(DeviceSettings.self, from: Data("{}".utf8)).readsMessages)
    #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(on)).readsMessages)
    func device(_ abilities: Set<PhoneAbility>, on: Bool = false) -> DeviceSnapshot {
      DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired, settings: on ? self.on : .init(), abilities: abilities)
    }
    #expect(!app.model.showsMessagesSwitch(for: device([.files])) && app.model.showsMessagesSwitch(for: device([.messages])) && app.model.showsMessagesSwitch(for: device([], on: true)))
  }

  @Test func offMeansOff() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hello", in: 7, from: ["+359888123456"], at: base)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone)
    try await Task.sleep(for: .milliseconds(300))
    let told = await phone.peerCapabilities, asked = await messages.asked
    #expect(told.incoming.union(told.outgoing).filter { $0.contains(".sms.") || $0.contains(".contacts.") }.isEmpty)
    #expect(asked.isEmpty && app.model.messages.isEmpty)
    await app.stop(phone)
  }

  @Test func fromThePhoneAndBack() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    for index in 0..<120 { await messages.add("Text \(index)", in: 7, from: ["+359888123456"], at: base + Int64(index) * 1000) }
    await messages.addContact("a", "BEGIN:VCARD\r\nVERSION:2.1\r\nFN:Ann\r\nTEL;CELL:0888 123 456\r\nEND:VCARD\r\n")
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    try await app.soon("the list") { app.model.messages[id]?.store.conversations.count == 1 }
    let model = try #require(app.model.messages[id])
    #expect(model.deviceName == "Phone")
    model.select(.conversation(7))
    try await app.soon("a page") { model.store.conversation(7)?.messages.count == 50 }
    await model.loadOlder()
    await model.loadOlder()
    #expect(model.store.conversation(7)?.messages.count == 120 && model.store.conversation(7)?.hasOlder == false)
    try await app.soon("names") { model.name(for: "+359888123456") == "Ann" }

    model.setDraft("On my way", for: .conversation(7))
    model.sendDraft(to: .conversation(7))
    try await app.soon("confirmed") { model.store.conversation(7)?.messages.last?.text == "On my way" && model.store.outgoing.isEmpty }
    let sent = await messages.sent
    #expect(sent.map(\.body) == [["version": .int(2), "sendSms": .bool(true), "phoneNumber": .string("+359888123456"), "addresses": .array([.object(["address": .string("+359888123456")])]),
                                  "messageBody": .string("On my way"), "subID": .int(1)]])
    #expect(model.store.conversation(7)?.messages.count == 121)

    try await messages.receive("Good", in: 7, from: "+359888123456")
    try await app.soon("the answer") { model.store.conversation(7)?.messages.last?.text == "Good" }

    // Nothing private in the log.
    let log = await app.log.text()
    #expect(log.contains("asked for text messages") && log.contains("text messages came after"))
    for secret in ["Ann", "888", "On my way", "Text 1", "Good"] { #expect(!log.contains(secret)) }

    // Off: everything is gone.
    var closed: [String] = []
    app.model.closeMessagesWindow = { closed.append($0) }
    let device = try #require(app.model.snapshot.devices.first { $0.id == id })
    app.model.setReadsMessages(false, for: device)
    #expect(app.model.messages.isEmpty && closed == [id])
    try await app.soon("off") { app.model.snapshot.devices.first { $0.id == id }?.settings.readsMessages == false }
    await app.stop(phone)
    #expect(app.model.messages.isEmpty)
  }

  /// A picture on its way through the real app, up to Downloads (here a folder of the test).
  @Test func savingAFile() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.addFile("P", [1, 2, 3])
    await messages.add("", in: 7, from: ["+359888123456"], at: base, files: [("P", "image/jpeg", nil)])
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    try await app.soon("the list") { app.model.messages[id]?.store.conversations.count == 1 }
    let model = try #require(app.model.messages[id]), message = try #require(model.store.conversation(7)?.messages.first)
    await model.save(message.files[0], of: message)
    guard case .saved(let url)? = model.fileState(message.files[0], of: message) else { Issue.record("not saved"); return }
    #expect(url.deletingLastPathComponent().path == app.downloads.path && url.pathExtension == "jpg")
    #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    model.showInFinder(url)
    #expect(app.opener.files == [[url.lastPathComponent]])
    await app.stop(phone)
  }

  @Test func aClickOnANotification() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hello", in: 7, from: ["+359888123456"], at: base)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    var opened: [String] = []
    app.model.openPanel = { opened.append("panel") }
    app.model.openMessagesWindow = { opened.append("messages \($0.selection == .conversation(8))") }
    func click(_ text: String, _ date: Date = .now) async { await app.model.respond(to: BannerResponse(device: id, notification: "n", title: "Ann", text: text, replyID: nil, choice: .open, shownAt: date)) }
    try await app.soon("the list") { app.model.messages[id]?.store.conversations.count == 1 }
    try await messages.receive("Are you there?", in: 8, from: "+359888000000")
    try await app.soon("the message") { app.model.messages[id]?.store.conversations.count == 2 }
    await click("Are you there?")
    await click("Something else")
    await click("Are you there?", .now - 600)
    #expect(opened == ["messages true", "panel", "panel"])
    // Off: always the panel.
    app.model.setReadsMessages(false, for: try #require(app.model.snapshot.devices.first { $0.id == id }))
    try await app.soon("off") { app.model.snapshot.devices.first { $0.id == id }?.settings.readsMessages == false }
    await click("Are you there?")
    #expect(opened.last == "panel" && opened.count == 4)
    await app.stop(phone)
  }

  /// The click started the app, which knows no device yet.
  @Test func aClickBeforeAnything() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hi", in: 8, from: ["+359888000000"], at: Packet.currentID())
    await messages.start()
    _ = try await phone.start()
    let id = await phone.identity.id
    var opened: [String] = []
    app.model.openPanel = { opened.append("panel") }
    app.model.openMessagesWindow = { _ in opened.append("messages") }
    app.model.patience.list = .seconds(4)
    let click = Task { await app.model.respond(to: BannerResponse(device: id, notification: "n", title: "Ann", text: "Hi", replyID: nil, choice: .open, shownAt: .now)) }
    try await Task.sleep(for: .milliseconds(50))
    try await app.start(phone, settings: on)
    await click.value
    #expect(opened == ["messages"])
    await app.stop(phone)
  }

  /// Another app's notification must open the panel at once, also after a new connection and while the device is away.
  @Test func otherClicksDoNotWait() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hello", in: 7, from: ["+359888123456"], at: base)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    var opened = 0
    app.model.openPanel = { opened += 1 }
    app.model.patience.list = .seconds(4)
    try await app.soon("the list") { app.model.messages[id]?.hasList == true }
    func click() async -> Duration { await ContinuousClock().measure { await app.model.respond(to: BannerResponse(device: id, notification: "n", title: "Chat", text: "Other", replyID: nil, choice: .open, shownAt: .now)) } }
    await phone.disconnect()
    try await app.soon("away") { app.model.messages[id]?.isConnected == false }
    let away = await click()
    try await app.connect(phone)
    let back = await click()
    #expect(away < .seconds(1) && back < .seconds(1) && opened == 2)
    await app.stop(phone)
  }

  /// The click started the app.
  @Test func aClickBeforeTheList() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    var opened: [String] = []
    app.model.openPanel = { opened.append("panel") }
    app.model.openMessagesWindow = { _ in opened.append("messages") }
    app.model.patience.list = .seconds(3)
    let click = Task { await app.model.respond(to: BannerResponse(device: id, notification: "n", title: "Ann", text: "Hi", replyID: nil, choice: .open, shownAt: .now)) }
    try await Task.sleep(for: .milliseconds(200))
    #expect(opened.isEmpty)
    try await messages.receive("Hi", in: 8, from: "+359888000000")
    await click.value
    #expect(opened == ["messages"])
    await app.stop(phone)
  }

  @Test func reconnecting() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hello", in: 7, from: ["+359888123456"], at: base)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    try await app.soon("the list") { app.model.messages[id]?.store.conversations.count == 1 }
    let model = try #require(app.model.messages[id])
    await messages.set(sending: .saysNothing)
    model.select(.conversation(7))
    try await app.soon("a page") { model.canWrite(to: .conversation(7)) }
    model.setDraft("Hi", for: .conversation(7))
    model.sendDraft(to: .conversation(7))
    try await app.soon("sent") { await messages.sent.count == 1 }
    await phone.disconnect()
    try await app.soon("unsure") { !model.isConnected && model.store.outgoing.map(\.state) == [.unconfirmed] }
    #expect(model.store.conversations.count == 1)
    await messages.add("Later", in: 8, from: ["+359888000000"], at: base + 5000)
    try await app.connect(phone)
    try await app.soon("the new list") { app.model.messages[id]?.store.conversations.count == 2 }
    #expect(app.model.messages[id] === model)
    try await Task.sleep(for: .milliseconds(300))
    #expect(await messages.sent.count == 1)
    await app.stop(phone)
  }

  @Test func unpairing() async throws {
    let phone = try phone(), messages = SimulatedMessages(phone)
    await messages.add("Hello", in: 7, from: ["+359888123456"], at: base)
    await messages.start()
    _ = try await phone.start()
    try await app.start(phone, settings: on)
    let id = await phone.identity.id
    try await app.soon("the list") { app.model.messages[id]?.store.conversations.count == 1 }
    await app.manager.unpair(id)
    try await app.soon("gone") { app.model.messages.isEmpty }
    await app.stop(phone)
  }
}
