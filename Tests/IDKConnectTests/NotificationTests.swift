import Foundation
import KDEConnectKit
import SimulatedPhone
import Testing
import UserNotifications
@testable import IDKConnect

struct BannerTests {
  private let device = String(repeating: "d", count: 32)

  private func notification(replyID: String? = nil) -> PhoneNotification {
    var notification = PhoneNotification(id: "0|com.chat|7|a:b", arrived: .now)
    (notification.appName, notification.title, notification.text, notification.replyID) = ("Chat", "Ann", "Hi", replyID)
    return notification
  }

  @Test(arguments: ["0|com.chat|7|null|10", "a:b", "with spaces", "👋|", "|"]) func bannerIDsSurvive(id: String) {
    let banner = BannerID(device: device, notification: id)
    #expect(BannerID(identifier: banner.identifier) == banner)
  }

  @Test(arguments: ["pairing-x", "unsent-x", "", "phone|", "phone||x", "phone|x|", UUID().uuidString]) func otherIdentifiers(identifier: String) {
    #expect(BannerID(identifier: identifier) == nil)
  }

  @Test func bannerContent() {
    let content = Banner.content(notification(replyID: "r"), from: device)
    #expect((content.title, content.subtitle, content.body) == ("Ann", "Chat", "Hi"))
    #expect(content.categoryIdentifier == Banner.replyCategory && content.sound != nil)
    #expect(Banner.content(notification(), from: device).categoryIdentifier == Banner.plainCategory)
    #expect(content.threadIdentifier == Banner.content(notification(), from: device).threadIdentifier)
    #expect(content.threadIdentifier != Banner.content(notification(), from: "other").threadIdentifier)
    // Without a title, the app's name takes its place and isn't said twice.
    var untitled = notification()
    untitled.title = ""
    let plain = Banner.content(untitled, from: device)
    #expect((plain.title, plain.subtitle) == ("Chat", ""))
  }

  @Test func categories() throws {
    let plain = Banner.category(replies: false, actions: []), reply = Banner.category(replies: true, actions: [])
    #expect(plain.identifier == Banner.plainCategory && plain.actions.isEmpty)
    #expect(reply.identifier == Banner.replyCategory && reply.actions.first is UNTextInputNotificationAction)
    let full = Banner.category(replies: true, actions: ["reply", "Archive"])
    #expect(full.actions.map(\.title) == ["Reply", "reply", "Archive"])
    #expect(Set(full.actions.map(\.identifier)).count == 3, "the phone's button can't be taken for our own")
    #expect([plain, reply, full].allSatisfy { $0.options.contains(.customDismissAction) })
    #expect(full.identifier == Banner.category(replies: true, actions: ["reply", "Archive"]).identifier)
    #expect(!full.identifier.contains("Archive"), "macOS may write it to its log")
    let others = [plain, reply, full, Banner.category(replies: false, actions: ["reply", "Archive"]), Banner.category(replies: true, actions: ["Archive", "reply"]),
                  Banner.category(replies: true, actions: ["reply|Archive"]), Banner.category(replies: true, actions: ["replyArchive"])]
    #expect(Set(others.map(\.identifier)).count == others.count)
  }

  @Test func categoriesAreLimited() {
    var categories = BannerCategories()
    let usual: Set = [Banner.plainCategory, Banner.replyCategory, CallBanner.category]
    func category(_ number: Int) -> UNNotificationCategory { Banner.category(replies: false, actions: ["\(number)"]) }
    var identifiers: Set<String> { Set(categories.all.map(\.identifier)) }
    func add(_ category: UNNotificationCategory) -> Bool { categories.add(category) }
    #expect(identifiers == usual)
    #expect(!add(Banner.category(replies: true, actions: [])))
    for number in 1...BannerCategories.most { #expect(add(category(number))) }
    #expect(!add(category(1)))
    // The first has just been used again, so the second is the oldest.
    #expect(add(category(41)))
    #expect(identifiers == usual.union(([1] + Array(3...41)).map { category($0).identifier }))
    // After a new launch, those from before are still there.
    var next = BannerCategories(known: categories.all)
    #expect(Set(next.all.map(\.identifier)) == identifiers)
    let isNew = next.add(category(42))
    #expect(isNew)
    #expect(next.all.count == BannerCategories.most + 3 && usual.isSubset(of: next.all.map(\.identifier)))
  }

  @Test func bannerButtons() {
    var notification = notification(replyID: "r")
    notification.actions = ["reply", "Archive"]
    let content = Banner.content(notification, from: device)
    #expect(content.categoryIdentifier == Banner.category(replies: true, actions: ["reply", "Archive"]).identifier)
    let identifier = BannerID(device: device, notification: "n").identifier
    let actions = Banner.category(replies: true, actions: ["reply", "Archive"]).actions.map(\.identifier)
    let choices = actions.map { BannerResponse(action: $0, text: "x", content: content, identifier: identifier)?.choice }
    #expect(choices == [.reply("x"), .action("reply"), .action("Archive")])
    #expect(BannerResponse(action: "action-2", text: nil, content: content, identifier: identifier) == nil)
    #expect(BannerResponse(action: "action--1", text: nil, content: content, identifier: identifier) == nil)
  }

  @Test func responses() {
    let content = Banner.content(notification(replyID: "r"), from: device)
    let identifier = BannerID(device: device, notification: "n").identifier
    func response(_ action: String, _ text: String? = nil) -> BannerResponse.Choice? {
      BannerResponse(action: action, text: text, content: content, identifier: identifier)?.choice
    }
    #expect(response(UNNotificationDefaultActionIdentifier) == .open)
    #expect(response(UNNotificationDismissActionIdentifier) == .dismiss)
    #expect(response(Banner.replyAction, "Hello") == .reply("Hello"))
    #expect(response("something else") == nil)
    let full = BannerResponse(action: Banner.replyAction, text: "x", content: content, identifier: identifier)
    #expect(full == BannerResponse(device: device, notification: "n", title: "Ann", text: "Hi", replyID: "r", choice: .reply("x")))
    #expect(BannerResponse(action: UNNotificationDefaultActionIdentifier, text: nil, content: content, identifier: "pairing-x") == nil)
  }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct NotificationTests {
  private let app: AppHarness
  private let phone: SimulatedPhone
  private var model: AppModel { app.model }

  init() throws {
    app = try AppHarness()
    phone = try SimulatedPhone()
  }

  private func notify(_ id: String = "a", replyID: String? = "r1", clearable: Bool = true, actions: [String] = []) async throws {
    var body: [String: JSONValue] = ["id": .string(id), "appName": .string("Chat"), "title": .string("Ann"), "text": .string("Hi"), "isClearable": .bool(clearable)]
    if let replyID { body["requestReplyId"] = .string(replyID) }
    if !actions.isEmpty { body["actions"] = .array(actions.map { .string($0) }) }
    try await phone.send(Packet(type: "kdeconnect.notification", body: body))
    try await app.soon("listed") { try app.device.notifications.contains { $0.id == id && $0.replyID == replyID && $0.actions == actions } }
  }

  /// Connects, and takes the request for the list out of the way.
  private func start() async throws {
    try await app.start(phone)
    _ = try await phone.received("kdeconnect.notification.request")
  }

  private func first() throws -> PhoneNotification { try #require(try app.device.notifications.first) }

  private func banner(_ choice: BannerResponse.Choice, _ id: String = "a", replyID: String? = "r1") async throws -> BannerResponse {
    BannerResponse(device: await phone.identity.id, notification: id, title: "Ann", text: "Hi", replyID: replyID, choice: choice)
  }

  private func disconnect() async throws {
    await phone.disconnect()
    try await app.soon("disconnected") { try app.device.connection != .connected }
  }

  @Test func repliesFromBannerAndPanel() async throws {
    try await start()
    try await notify()
    #expect(await model.reply("From the panel", to: try first(), on: try app.device))
    #expect(try await phone.received("kdeconnect.notification.reply").body == ["requestReplyId": .string("r1"), "message": .string("From the panel")])
    #expect(model.answered?.notification == "a")
    await model.respond(to: try await banner(.reply("From the banner")))
    #expect(try await phone.received("kdeconnect.notification.reply").body == ["requestReplyId": .string("r1"), "message": .string("From the banner")])
    #expect(model.unsentReplies.isEmpty && app.banners.notices.isEmpty)
    await app.stop(phone)
  }

  /// The reply may have started the app, before the phone has sent its list.
  @Test func bannerReplyBeforeTheList() async throws {
    try await start()
    await model.respond(to: try await banner(.reply("Hi"), "not listed", replyID: "r9"))
    #expect(try await phone.received("kdeconnect.notification.reply").string("requestReplyId") == "r9")
    await app.stop(phone)
  }

  @Test func keepsUnsentReplies() async throws {
    try await start()
    try await notify()
    let (notification, device) = (try first(), try app.device)
    try await disconnect()
    #expect(await !model.reply("Hello", to: notification, on: device))
    #expect(model.unsentReplies.map(\.text) == ["Hello"] && model.unsentReplies.first?.problem == .notSent)
    #expect(model.answered == nil)

    let unsent = try #require(model.unsentReplies.first)
    await model.sendAgain(unsent)
    #expect(model.unsentReplies.count == 1 && model.unsentReplies.first?.problem == .notSent, "still disconnected")

    try await app.connect(phone)
    #expect(model.unsentReplies.count == 1)
    await model.sendAgain(unsent)
    #expect(model.unsentReplies.first.map(model.problem) == .gone && model.unsentReplies.first?.text == "Hello")

    try await notify(replyID: "r2")
    #expect(model.unsentReplies.first.map(model.problem) == .notSent, "it is there again")
    await model.sendAgain(unsent)
    #expect(try await phone.received("kdeconnect.notification.reply").body == ["requestReplyId": .string("r2"), "message": .string("Hello")])
    #expect(model.unsentReplies.isEmpty)
    await app.stop(phone)
  }

  @Test func saysWhenABannerReplyFails() async throws {
    try await start()
    try await notify()
    try await disconnect()
    await model.respond(to: try await banner(.reply("Hello")))
    #expect(model.unsentReplies.map(\.text) == ["Hello"] && app.banners.notices.count == 1)
    #expect(model.selectedID == (await phone.identity.id), "where the panel should open")
    model.discard(try #require(model.unsentReplies.first))
    #expect(model.unsentReplies.isEmpty)
    await app.stop(phone)
  }

  /// It has left the network without a word, which the Mac notices only after a while.
  @Test func repliesToAPhoneThatIsGone() async throws {
    try await start()
    try await notify()
    let (notification, device) = (try first(), try app.device)
    await phone.vanish()
    // On one Mac the system takes a lot before it notices that nobody reads.
    let filler = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: 200_000))])
    for _ in 0..<40 { Task { [app] in try? await app.manager.send(filler, to: device.id) } }
    try await Task.sleep(for: .milliseconds(200))
    #expect(await !model.reply("Hello", to: notification, on: device))
    #expect(model.unsentReplies.map(\.text) == ["Hello"] && model.unsentReplies.first?.problem == .notConfirmed)
    #expect(model.answered == nil && model.sendingBanners.isEmpty)
    await app.stop(phone)
  }

  /// Answering or dismissing a banner can start the app, before the phone has connected.
  @Test func bannersWaitForThePhone() async throws {
    try await start()
    try await notify()
    try await disconnect()
    model.patience.connection = .seconds(5)
    let (reply, dismissal) = (try await banner(.reply("Early")), try await banner(.dismiss))
    let responses = Task { [model] in
      await model.respond(to: reply)
      await model.respond(to: dismissal)
    }
    try await Task.sleep(for: .milliseconds(100))
    try await app.connect(phone)
    #expect(try await phone.received("kdeconnect.notification.reply").string("message") == "Early")
    // It is dismissed as soon as it is listed.
    try await phone.send(Packet(type: "kdeconnect.notification", body: ["id": .string("a"), "title": .string("Ann"), "isClearable": .bool(true)]))
    await responses.value
    try await app.soon("dismissed") { try app.device.notifications.isEmpty }
    #expect(model.unsentReplies.isEmpty && app.banners.notices.isEmpty)
    await app.stop(phone)
  }

  @Test func sendingAgainTwiceSendsOnce() async throws {
    try await start()
    try await notify()
    let (notification, device) = (try first(), try app.device)
    try await disconnect()
    await model.reply("Once", to: notification, on: device)
    try await app.connect(phone)
    try await notify()
    let unsent = try #require(model.unsentReplies.first)
    async let one: Void = model.sendAgain(unsent)
    async let two: Void = model.sendAgain(unsent)
    _ = await (one, two)
    #expect(try await phone.received("kdeconnect.notification.reply").string("message") == "Once")
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.notification.reply", within: .milliseconds(200)) }
    await app.stop(phone)
  }

  @Test func emptyRepliesAreNotSent() async throws {
    try await start()
    try await notify()
    #expect(await !model.reply(" \n", to: try first(), on: try app.device))
    await model.respond(to: try await banner(.reply("")))
    #expect(model.unsentReplies.isEmpty)
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.notification.reply", within: .milliseconds(200)) }
    await app.stop(phone)
  }

  /// Someone reads the message on the phone while the answer is being typed here.
  @Test func draftsOutliveTheirNotification() async throws {
    try await start()
    try await notify("a")
    try await notify("b")
    let id = await phone.identity.id
    model.drafts = [BannerID(device: id, notification: "a"): "Half a rep", BannerID(device: id, notification: "b"): " "]
    for id in ["a", "b"] { try await phone.send(Packet(type: "kdeconnect.notification", body: ["id": .string(id), "isCancel": .bool(true)])) }
    try await app.soon("gone") { try app.device.notifications.isEmpty }
    #expect(model.drafts.isEmpty && model.unsentReplies.map(\.text) == ["Half a rep"] && model.unsentReplies.first?.title == "Ann")
    await app.stop(phone)
  }

  @Test func dismissing() async throws {
    try await start()
    try await notify("a")
    try await notify("fixed", clearable: false)
    await model.dismiss(try first(), on: try app.device)
    #expect(try app.device.notifications.count == 2, "it can't be dismissed")
    await model.respond(to: try await banner(.dismiss, "fixed"))
    await model.respond(to: try await banner(.dismiss, "a"))
    #expect(try await phone.received("kdeconnect.notification.request").body == ["cancel": .string("a")])
    try await app.soon("gone") { try app.device.notifications.map(\.id) == ["fixed"] }
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.notification.request", within: .milliseconds(200)) }
    await app.stop(phone)
  }

  // MARK: Buttons

  private func nothingIsPressed() async {
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.notification.action", within: .milliseconds(200)) }
  }

  @Test func pressesAButton() async throws {
    try await start()
    try await notify(actions: ["Mark as read 👍", "Archive"])
    let hosted = try await Hosted(PanelView(model: model))
    #expect(hosted.elements.contains { $0.role == "AXButton" && $0.name == "Archive, Ann" })
    await model.press("Mark as read 👍", of: try first(), on: try app.device)
    #expect(try await phone.received("kdeconnect.notification.action").body == ["key": .string("a"), "action": .string("Mark as read 👍")])
    #expect(model.result == "Sent to Test Phone")
    #expect(try app.device.notifications.count == 1, "it stays until the phone removes it")
    await model.respond(to: try await banner(.action("Archive")))
    #expect(try await phone.received("kdeconnect.notification.action").string("action") == "Archive")
    #expect(app.banners.notices.isEmpty)
    await app.stop(phone)
  }

  @Test func pressNeedsTheNotification() async throws {
    try await start()
    try await notify(actions: ["Archive"])
    let (old, device) = (try first(), try app.device)
    try await notify(actions: ["Delete"])
    await model.press("Archive", of: old, on: device)
    #expect(model.result == "That notification has changed.")
    await model.respond(to: try await banner(.action("Archive")))
    #expect(app.banners.notices == ["Not sent to Test Phone"])
    try await phone.send(Packet(type: "kdeconnect.notification", body: ["id": .string("a"), "isCancel": .bool(true)]))
    try await app.soon("gone") { try app.device.notifications.isEmpty }
    await model.press("Delete", of: old, on: device)
    #expect(model.result == "That notification has changed.")
    await nothingIsPressed()
    await app.stop(phone)
  }

  /// Apps on the phone use the same ID again for something else.
  @Test func pressNeedsTheSameContent() async throws {
    try await start()
    try await notify(actions: ["Delete"])
    let (old, device) = (try first(), try app.device), oldBanner = try await banner(.action("Delete"))
    try await phone.send(Packet(type: "kdeconnect.notification", body: [
      "id": .string("a"), "appName": .string("Chat"), "title": .string("Contract"), "text": .string("Hi"), "silent": .bool(true), "actions": .array([.string("Delete")])]))
    try await app.soon("changed") { try first().title == "Contract" }
    await model.press("Delete", of: old, on: device)
    #expect(model.result == "That notification has changed.")
    await model.respond(to: oldBanner)
    #expect(app.banners.notices == ["Not sent to Test Phone"])
    await nothingIsPressed()
    await model.press("Delete", of: try first(), on: device)
    _ = try await phone.received("kdeconnect.notification.action")
    await app.stop(phone)
  }

  @Test func pressNeedsAConnection() async throws {
    try await start()
    try await notify(actions: ["Delete"])
    let (notification, device) = (try first(), try app.device)
    try await disconnect()
    await model.press("Delete", of: notification, on: device)
    #expect(model.result == "It couldn't be sent. Test Phone isn't connected.")
    try await app.connect(phone)
    try await notify(actions: ["Delete"])
    await nothingIsPressed()
    await app.stop(phone)
  }

  /// The press may have started the app.
  @Test func bannerStartsTheApp() async throws {
    try await start()
    try await notify(actions: ["Archive"])
    try await disconnect()
    let response = try await banner(.action("Archive"))
    model.patience = (.seconds(4), .seconds(4), .seconds(4))
    let pressing = Task { [model] in await model.respond(to: response) }
    try await app.connect(phone)
    try await notify(actions: ["Archive"])
    await pressing.value
    #expect(try await phone.received("kdeconnect.notification.action").string("key") == "a")
    #expect(app.banners.notices.isEmpty)

    try await disconnect()
    model.patience = (.milliseconds(100), .milliseconds(100), .milliseconds(500))
    await model.respond(to: response)
    #expect(app.banners.notices == ["Not sent to Test Phone"])
    await app.stop(phone)
  }

  @Test func switchStopsNotifications() async throws {
    try await start()
    try await notify()
    try await app.soon("shown") { app.banners.shown == ["a"] }
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.notification"))
    model.setNotifications(false, for: try app.device)
    try await app.soon("rows and banners gone") { try app.device.notifications.isEmpty && app.banners.shown.isEmpty }
    try await app.soon("saved") { try !app.device.settings.notifications }
    try await app.connect(phone)
    try await app.soon("not offered") { await !phone.peerCapabilities.incoming.contains("kdeconnect.notification") }
    await app.stop(phone)
  }

  @Test func unpairingRemovesBannersAndIcons() async throws {
    try await start()
    try await notify()
    let id = await phone.identity.id
    let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    #expect(app.icons.save(png, hash: "ab", device: id) != nil)
    try await app.soon("shown") { app.banners.shown == ["a"] }
    model.unpair(try app.device)
    try await app.soon("forgotten") { app.banners.shown.isEmpty && app.icons.url(for: "ab", device: id) == nil }
    await app.stop(phone)
  }

  /// Its banner is still waiting for the icon at that moment.
  @Test func unpairingStopsWaitingBanners() async throws {
    try await start()
    var packet = Packet(type: "kdeconnect.notification", body: ["id": .string("a"), "title": .string("Ann"), "payloadHash": .string("ab")])
    packet.payloadSize = 100
    try await phone.send(packet, payload: [UInt8](repeating: 1, count: 100), fault: .stall)
    try await app.soon("listed") { try app.device.notifications.count == 1 }
    #expect(app.banners.shown.isEmpty)
    model.unpair(try app.device)
    try await Task.sleep(for: .milliseconds(1300))
    #expect(app.banners.shown.isEmpty)
    await app.stop(phone)
  }

  @Test func openingSelectsThePhone() async throws {
    try await start()
    await model.respond(to: try await banner(.open))
    #expect(model.selectedID == (await phone.identity.id))
    await app.stop(phone)
  }
}
