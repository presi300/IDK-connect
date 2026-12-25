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
    let categories = Dictionary(uniqueKeysWithValues: Banner.categories.map { ($0.identifier, $0) })
    #expect(categories[Banner.plainCategory]?.actions.isEmpty == true)
    #expect(categories[Banner.replyCategory]?.actions.first is UNTextInputNotificationAction)
    #expect(categories.count == 2 && categories.values.allSatisfy { $0.options.contains(.customDismissAction) })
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
    #expect(full == BannerResponse(device: device, notification: "n", title: "Ann", replyID: "r", choice: .reply("x")))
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

  private func notify(_ id: String = "a", replyID: String? = "r1", clearable: Bool = true) async throws {
    var body: [String: JSONValue] = ["id": .string(id), "appName": .string("Chat"), "title": .string("Ann"), "text": .string("Hi"), "isClearable": .bool(clearable)]
    if let replyID { body["requestReplyId"] = .string(replyID) }
    try await phone.send(Packet(type: "kdeconnect.notification", body: body))
    try await app.soon("listed") { try app.device.notifications.contains { $0.id == id && $0.replyID == replyID } }
  }

  /// Connects, and takes the request for the list out of the way.
  private func start() async throws {
    try await app.start(phone)
    _ = try await phone.received("kdeconnect.notification.request")
  }

  private func first() throws -> PhoneNotification { try #require(try app.device.notifications.first) }

  private func banner(_ choice: BannerResponse.Choice, _ id: String = "a", replyID: String? = "r1") async throws -> BannerResponse {
    BannerResponse(device: await phone.identity.id, notification: id, title: "Ann", replyID: replyID, choice: choice)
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
