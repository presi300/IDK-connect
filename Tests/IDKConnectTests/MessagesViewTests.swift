import AppKit
import KDEConnectKit
import SwiftUI
import Testing
@testable import IDKConnect

private func text(_ id: Int64, in conversation: Int64 = 7, at time: Int64, type: Int64 = 1, unread: Bool = false, from addresses: [String] = ["+359888123456"], _ text: String, picture: Bool = false) -> TextMessage {
  var item: [String: JSONValue] = [
    "_id": .int(id), "thread_id": .int(conversation), "date": .int(time), "type": .int(type), "read": .int(unread ? 0 : 1), "body": .string(text),
    "addresses": .array(addresses.map { .object(["address": .string($0)]) })]
  if picture { item["attachments"] = .array([.object(["part_id": .int(1), "mime_type": .string("image/jpeg"), "unique_identifier": .string("P")])]) }
  return TextMessage.all(in: Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .array([.object(item)])]))[0]
}

@MainActor @Suite struct MessagesViewTests {
  @Test func timesInTheList() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let now = Date(timeIntervalSince1970: 1_700_000_000)  // Tuesday, 14 November 2023, 22:13
    func short(_ ago: Double) -> String { MessageText.short(now.addingTimeInterval(-ago), now: now, calendar: calendar, locale: Locale(identifier: "en_GB")) }
    #expect(short(60) == "22:12")
    #expect(short(86_400) == "Mon")
    #expect(short(6 * 86_400) == "Wed")
    #expect(short(7 * 86_400) == "07/11/2023")
  }

  @Test func onlyWebAddressesAreLinks() {
    func links(_ text: String) -> [String] { MessageText.linked(text).runs.compactMap { $0.link?.absoluteString } }
    #expect(links("See https://example.com/a?b=1, ok") == ["https://example.com/a?b=1"])
    #expect(links("ann@example.com or tel:123 or file:///etc/passwd or +359888123456") == [])
    #expect(links("Hello") == [])
    let whole = "go to http://a.example/x now"
    #expect(String(MessageText.linked(whole).characters) == whole)
  }

  @Test func rows() {
    let base: Int64 = 1_700_000_000_123, two = ["+1", "+2"]
    let all = [text(1, at: base, from: two, "a"), text(2, at: base + 1000, from: two, "b"), text(3, at: base + 2000, from: ["+2", "+1"], "c"),
               text(4, at: base + 3000, type: 2, from: two, "d"), text(5, at: base + 4000, from: ["+2", "+1"], "e"), text(6, at: base + 4_000_000, from: ["+2", "+1"], "f")]
    func look(_ isGroup: Bool) -> [String] {
      MessageRow.all(all, [], isGroup: isGroup) { "n" + $0 }.map { row in
        switch row {
        case .time: "time"
        case .message(let message, let sender): message.text + (sender.map { " " + $0 } ?? "")
        case .outgoing: "out"
        }
      }
    }
    #expect(look(true) == ["time", "a n+1", "b", "c n+2", "d", "e n+2", "time", "f n+2"])
    #expect(look(false) == ["time", "a", "b", "c", "d", "e", "time", "f"])
  }

  @Test func wordsInTheList() {
    #expect(MessageText.preview(text(1, at: 1, "Hi\n there")) == "Hi there")
    #expect(MessageText.preview(text(1, at: 1, type: 2, "Hi")) == "You: Hi")
    #expect(MessageText.preview(text(1, at: 1, "", picture: true)) == "Picture")
    #expect(MessageText.preview(nil) == "")
    #expect(MessageText.label(title: "Ann", text: "Hi", time: "12:40", isUnread: true, hasProblem: true) == "unread, Ann, a message wasn't sent or confirmed, Hi, 12:40")
  }

  @Test func theWindowIsNeverKept() {
    let window = MessagesWindow(model: MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in })
    #expect(!window.window.isRestorable && window.window.title == "Messages: Phone")
  }
}

/// IDK_PICTURES=<folder> scripts/test --filter MessagesPictures
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["IDK_PICTURES"] != nil)) struct MessagesPictures {
  @Test func draw() async throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["IDK_PICTURES"]!), now = Packet.currentID()
    func model() throws -> MessagesModel {
      let model = MessagesModel(deviceID: "a", deviceName: "Nothing Phone 2a") { _, address, _ in if address.hasSuffix("56") { throw ManagerError.notConfirmed } }
      let ann = [
        text(1, at: now - 90_000_123, "Do you want to come over on Saturday? We found the old projector, and Bo has the slides from 2009."),
        text(2, at: now - 89_000_123, type: 2, "Yes! Shall I bring anything?"),
        text(3, at: now - 600_123, "Just yourself. Here's the way: https://example.com/map/12"), text(4, at: now - 500_123, "", picture: true),
        text(5, at: now - 400_123, type: 2, "Looks great, see you then")]
      let bank = [text(1, in: 8, at: now - 30_000_123, unread: true, from: ["Test Bank"], "Your code is 123456. Never tell it to anyone.")]
      let group = [text(1, in: 9, at: (now / 1000 - 200_000) * 1000, from: ["+359888000001", "+359888000002"], "Who brings the cake?"), text(2, in: 9, at: (now / 1000 - 199_900) * 1000, from: ["+359888000002", "+359888000001"], "Me")]
      let others = (0..<12).map { text(1, in: 20 + $0, at: now - 400_000_123 - $0 * 90_000_000, from: ["+35988811000\($0)"], "An older message that is too long to fit into one line of the list") }
      model.connected(MessagesLine(page: { id, _ in id == 7 ? ann : id == 8 ? bank : id == 9 ? group : [] }, file: { _ in [] }, askAgain: {}))
      model.handle(.messages(ann + bank + group + others))
      model.handle(.contacts(["1": ContactCard("FN:Ann Example\r\nTEL:0888123456")!, "2": ContactCard("FN:Bo Example\r\nTEL:0888000001")!, "3": ContactCard("FN:Cleo Example\r\nTEL:0888000002")!]))
      model.select(.conversation(7))
      return model
    }
    let talk = try model(), group = try model(), new = try model()
    try await Task.sleep(for: .milliseconds(100))
    talk.setDraft("On my way", for: .conversation(7))
    talk.sendDraft(to: .conversation(7))
    talk.setDraft(String(repeating: "This is long. ", count: 14), for: .conversation(7))
    group.select(.conversation(9))
    new.isWritingNew = true
    try await Task.sleep(for: .milliseconds(100))
    for (name, model) in [("talk", talk), ("group", group), ("new", new)] {
      for (mode, dark) in [("light", false), ("dark", true)] {
        let content = HStack(spacing: 0) {
          ConversationList(model: model).frame(width: 250)
          Divider()
          if model.isWritingNew { NewMessageView(model: model) } else { ConversationView(model: model, target: model.selection!) }
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content.frame(width: 760, height: 520).background(Color(nsColor: .windowBackgroundColor))))
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "messages-\(name)-\(mode).png"))
      }
    }
  }
}
