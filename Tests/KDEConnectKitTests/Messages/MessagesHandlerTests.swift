import Foundation
import KDEConnectKit
import Synchronization
import Testing

private let base: Int64 = 1_700_000_000_123

/// Plays the device, and writes down what the handler tells.
private final class Line: Sendable {
  struct State { var sent: [Packet] = [], events: [String] = [], messages: [TextMessage] = [], cards: [String: ContactCard] = [:], declined = 0 }
  let state = Mutex(State())
  let answer: @Sendable (Packet) -> [Packet]
  let handler: MessagesHandler

  init(contacts: Bool = false, answer: @escaping @Sendable (Packet) -> [Packet]) {
    self.answer = answer
    let box = Mutex<Line?>(nil)
    let held = Held(box)
    handler = MessagesHandler(
      wantsContacts: { contacts },
      fetch: { packet in if packet.payloadPort == nil { throw PayloadError.badPort }; return [1, 2, 3] },
      decline: { _ in held.box.withLock { $0 }?.state.withLock { $0.declined += 1 } },
      times: .init(answer: .milliseconds(400), file: .milliseconds(400), quiet: .milliseconds(150), settle: .milliseconds(150), group: .milliseconds(20)),
      onEvent: { event, _ in held.box.withLock { $0 }?.note(event) })
    held.box.withLock { $0 = self }
  }
  final class Held: Sendable { let box: Mutex<Line?>; init(_ box: consuming Mutex<Line?>) { self.box = box } }

  private func note(_ event: MessagesEvent) {
    state.withLock { state in
      switch event {
      case .started: break
      case .messages(let all): state.events.append("messages"); state.messages += all
      case .listEnded: state.events.append("ended")
      case .silent: state.events.append("silent")
      case .contacts(let cards): state.events.append("contacts"); state.cards = cards
      case .contactsSilent: state.events.append("contacts silent")
      case .stopped: state.events.append("stopped")
      }
    }
  }
  func connect() async {
    await handler.connected { [weak self] packet in
      guard let self else { return }
      state.withLock { $0.sent.append(packet) }
      for reply in answer(packet) { Task { await self.handler.receive(reply) } }
    }
  }
  func sent(_ type: String) -> [Packet] { state.withLock { $0.sent.filter { $0.type == "kdeconnect." + type } } }
  var events: [String] { state.withLock { $0.events } }
  func until(_ condition: @Sendable (State) -> Bool) async throws {
    for _ in 0..<300 { if state.withLock({ condition($0) }) { return }; try await Task.sleep(for: .milliseconds(10)) }
    Issue.record("nothing came: \(events)")
  }
}

@Suite struct MessagesHandlerTests {
  @Test func whatItUses() {
    #expect(MessagesHandler.receives == ["kdeconnect.sms.messages", "kdeconnect.sms.attachment_file", "kdeconnect.contacts.response_uids_timestamps", "kdeconnect.contacts.response_vcards"])
    #expect(MessagesHandler.sends == ["kdeconnect.sms.request", "kdeconnect.sms.request_conversations", "kdeconnect.sms.request_conversation", "kdeconnect.sms.request_attachment",
                                      "kdeconnect.contacts.request_all_uids_timestamps", "kdeconnect.contacts.request_vcards_by_uid"])
  }

  @Test func theList() async throws {
    let line = Line { $0.type.hasSuffix("conversations") ? (1...200).map { smsPacket([smsItem(1, in: $0, at: base + $0)]) } : [] }
    await line.connect()
    try await line.until { $0.events.last == "ended" }
    #expect(line.sent("sms.request_conversations").count == 1)
    #expect(line.sent("contacts.request_all_uids_timestamps").isEmpty)
    #expect(line.state.withLock { Set($0.messages.map(\.id.conversation)).count } == 200)
    // Not one event for each of them.
    #expect(line.events.count < 60)
    // What comes later comes at once, and doesn't end the list again.
    await line.handler.receive(smsPacket([smsItem(2)]))
    try await line.until { $0.messages.count == 201 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(line.events.filter { $0 == "ended" }.count == 1)
  }

  @Test func silence() async throws {
    let asked = Mutex(0)
    let line = Line { packet in
      guard packet.type.hasSuffix("conversations") else { return [] }
      return asked.withLock { $0 += 1; return $0 } == 1 ? [] : [smsPacket([smsItem()])]
    }
    await line.connect()
    try await line.until { !$0.events.isEmpty }
    try await Task.sleep(for: .milliseconds(500))
    #expect(line.events == ["silent"])
    await line.handler.askAgain()
    try await line.until { $0.events.last == "ended" }
    #expect(line.events == ["silent", "messages", "ended"])
  }

  @Test func pages() async throws {
    let line = Line { packet in
      guard packet.type.hasSuffix("request_conversation") else { return [] }
      let end = packet.int("rangeStartTimestamp") ?? base
      return [smsPacket((0..<50).map { smsItem(end - $0, at: end - $0) })]
    }
    await line.connect()
    let first = try await line.handler.page(of: 7, before: nil)
    #expect(first.count == 50)
    let second = try await line.handler.page(of: 7, before: base - 49)
    #expect(second.count == 50 && second.allSatisfy { $0.id.time <= base - 49 })
    let asked = line.sent("sms.request_conversation").map(\.body)
    #expect(asked == [["threadID": .int(7), "numberToRequest": .int(50)], ["threadID": .int(7), "numberToRequest": .int(50), "rangeStartTimestamp": .int(base - 49)]])
    #expect(line.state.withLock { $0.messages.isEmpty })
  }

  @Test func whatComesByItselfIsNoPage() async throws {
    let line = Line { _ in [] }
    await line.connect()
    async let page = line.handler.page(of: 7, before: nil)
    while line.sent("sms.request_conversation").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    await line.handler.receive(smsPacket([smsItem(90, in: 8, at: base + 5)]))
    await line.handler.receive(smsPacket([smsItem(91, at: base + 6), smsItem(90, at: base + 5)]))
    try await Task.sleep(for: .milliseconds(50))
    await line.handler.receive(smsPacket((1...50).map { smsItem($0, at: base + $0) }))
    #expect(try await page.count == 50)
    try await line.until { $0.messages.count == 3 }
  }

  /// The list's packet for this conversation comes first, and the page a good while later.
  @Test func aSlowPage() async throws {
    let line = Line { _ in [] }
    await line.connect()
    let page = Task { try await line.handler.page(of: 7, before: nil) }
    while line.sent("sms.request_conversation").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    await line.handler.receive(smsPacket([smsItem(50, at: base + 50)]))
    try await Task.sleep(for: .milliseconds(300))
    await line.handler.receive(smsPacket((1...50).map { smsItem($0, at: base + $0) }))
    #expect(try await page.value.count == 50)
  }
  @Test func noTwoAnswersAreTheSame() async throws {
    let count = Mutex(Int64(0))
    let line = Line { $0.type.hasSuffix("request_conversation") ? [smsPacket([smsItem(count.withLock { $0 += 1; return $0 })])] : [] }
    await line.connect()
    await #expect(throws: MessagesError.silent) { try await line.handler.page(of: 7, before: nil) }
  }

  @Test func aShortConversation() async throws {
    let line = Line { $0.type.hasSuffix("request_conversation") ? [smsPacket($0.int("threadID") == 7 ? [smsItem(1)] : [])] : [] }
    await line.connect()
    #expect(try await line.handler.page(of: 7, before: nil).count == 1)
    #expect(try await line.handler.page(of: 8, before: nil).isEmpty)
  }

  @Test func oneQuestionAtATime() async throws {
    let line = Line { _ in [] }
    await line.connect()
    let first = Task { try await line.handler.page(of: 7, before: nil) }, second = Task { try await line.handler.page(of: 8, before: nil) }
    while line.sent("sms.request_conversation").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(line.sent("sms.request_conversation").count == 1)
    for page in [first, second] { await #expect(throws: MessagesError.silent) { try await page.value } }
    #expect(line.sent("sms.request_conversation").count == 2)
  }

  @Test func afterTheEnd() async throws {
    let line = Line { _ in [] }
    await line.connect()
    let page = Task { try await line.handler.page(of: 7, before: nil) }
    while line.sent("sms.request_conversation").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    await line.handler.disconnected()
    await #expect(throws: MessagesError.notConnected) { try await page.value }
    await #expect(throws: MessagesError.notConnected) { try await line.handler.page(of: 7, before: nil) }
    await line.handler.receive(smsPacket([smsItem()]))
    try await Task.sleep(for: .milliseconds(500))
    #expect(line.events.last == "stopped" && !line.events.contains("messages"))
  }

  @Test func contacts() async throws {
    let line = Line(contacts: true) { packet in
      switch packet.type {
      case "kdeconnect.contacts.request_all_uids_timestamps":
        return [Packet(type: "kdeconnect.contacts.response_uids_timestamps", body: ["uids": .array((0..<50).map { .string("u\($0)") })])]
      case "kdeconnect.contacts.request_vcards_by_uid":
        let ids = packet.strings("uids") ?? []
        // One page gets lost.
        if ids.contains("u20") { return [] }
        var body: [String: JSONValue] = ["uids": .array(ids.map(JSONValue.string))]
        for id in ids { body[id] = .string("FN:\(id)\r\nTEL:1") }
        return [Packet(type: "kdeconnect.contacts.response_vcards", body: body)]
      default: return []
      }
    }
    await line.connect()
    try await line.until { $0.events.contains("contacts") }
    #expect(line.sent("contacts.request_vcards_by_uid").map { $0.strings("uids")?.count } == [20, 20, 10])
    #expect(line.state.withLock { $0.cards.count } == 30)
    #expect(line.state.withLock { $0.cards["u3"]?.name } == "u3")
  }

  @Test func contactsNotAllowed() async throws {
    let line = Line(contacts: true) { $0.type.hasSuffix("conversations") ? [smsPacket([smsItem()])] : [] }
    await line.connect()
    try await line.until { $0.events.contains("contacts silent") && $0.events.contains("ended") }
  }

  @Test func files() async throws {
    let line = Line { packet in
      guard packet.type.hasSuffix("request_attachment") else { return [] }
      var other = Packet(type: "kdeconnect.sms.attachment_file", body: ["filename": .string("OTHER")]), right = Packet(type: "kdeconnect.sms.attachment_file", body: ["filename": .string("PART_1")])
      (other.payloadPort, right.payloadPort) = (1, 2)
      return packet.string("unique_identifier") == "PART_1" ? [other, right] : []
    }
    await line.connect()
    let message = sms(extra: ["attachments": .array(["PART_1", "PART_2"].map { .object(["part_id": .int(3), "mime_type": .string("image/png"), "unique_identifier": .string($0)]) })])
    #expect(try await line.handler.file(message.files[0]) == [1, 2, 3])
    #expect(line.sent("sms.request_attachment").first?.body == ["part_id": .int(3), "unique_identifier": .string("PART_1")])
    try await line.until { $0.declined == 1 }
    await #expect(throws: MessagesError.silent) { try await line.handler.file(message.files[1]) }
  }
}
