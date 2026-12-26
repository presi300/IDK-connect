import Foundation
import KDEConnectKit
import Synchronization

/// Plays the part of the phone that has text messages and contacts. All of it is made up.
public actor SimulatedMessages {
  public enum Sending: Sendable { case sends, sendsSlowly(Duration), fails, saysNothing }
  public static let abilities: Set<String> = ["kdeconnect.sms.request", "kdeconnect.sms.request_conversations", "kdeconnect.sms.request_conversation", "kdeconnect.sms.request_attachment"]
  public static let contactAbilities: Set<String> = ["kdeconnect.contacts.request_all_uids_timestamps", "kdeconnect.contacts.request_vcards_by_uid"]

  private let phone: SimulatedPhone
  private var messages: [[String: JSONValue]] = []
  private var cards: [String: String] = [:]
  private var files: [String: [UInt8]] = [:]
  private var nextNumber: Int64 = 1
  private var tasks: [Task<Void, any Error>] = []
  /// Whether its user has allowed it to read them.
  public var isAllowed = true
  public var sending = Sending.sends
  public private(set) var asked: [Packet] = []
  public var sent: [Packet] { asked.filter { $0.type == "kdeconnect.sms.request" } }

  public init(_ phone: SimulatedPhone) { self.phone = phone }

  public func set(allowed: Bool) { isAllowed = allowed }
  public func set(sending: Sending) { self.sending = sending }
  public func addContact(_ id: String, _ card: String) { cards[id] = card }
  public func addFile(_ name: String, _ bytes: [UInt8]) { files[name] = bytes }

  @discardableResult public func add(_ text: String, in conversation: Int64, from addresses: [String], at time: Int64, type: Int64 = 1, isUnread: Bool = false,
                                     files: [(name: String, kind: String, preview: [UInt8]?)] = []) -> [String: JSONValue] {
    var item: [String: JSONValue] = [
      "_id": .int(nextNumber), "thread_id": .int(conversation), "date": .int(time), "type": .int(type), "read": .int(isUnread ? 0 : 1), "event": .int(1), "sub_id": .int(1),
      "body": .string(text), "addresses": .array(addresses.map { .object(["address": .string($0)]) })]
    if !files.isEmpty {
      item["attachments"] = .array(files.enumerated().map { index, file in
        var one: [String: JSONValue] = ["part_id": .int(Int64(index + 1)), "mime_type": .string(file.kind), "unique_identifier": .string(file.name)]
        if let preview = file.preview { one["encoded_thumbnail"] = .string(Data(preview).base64EncodedString()) }
        return .object(one)
      })
    }
    nextNumber += 1
    messages.append(item)
    return item
  }

  /// Someone writes, and the phone tells by itself.
  public func receive(_ text: String, in conversation: Int64, from address: String) async throws {
    try await tell(add(text, in: conversation, from: [address], at: Packet.currentID(), isUnread: true))
  }

  private func tell(_ item: [String: JSONValue]) async throws { try await phone.send(Self.packet([item])) }
  private static func packet(_ items: [[String: JSONValue]]) -> Packet { Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .array(items.map(JSONValue.object))]) }
  private func time(_ item: [String: JSONValue]) -> Int64 { if case .int(let time)? = item["date"] { time } else { 0 } }

  public func start() {
    for type in Self.abilities.union(Self.contactAbilities) {
      tasks.append(Task { [phone] in
        while !Task.isCancelled {
          let packet = try await phone.received(type, within: .seconds(86_400))
          await self.answer(packet)
        }
      })
    }
  }
  public func stop() { for task in tasks { task.cancel() } }

  private func answer(_ packet: Packet) async {
    asked.append(packet)
    switch packet.type {
    case "kdeconnect.sms.request_conversations":
      guard isAllowed else { return }
      let newest = Dictionary(grouping: messages) { $0["thread_id"]! == .null ? 0 : Self.thread($0) }.values.compactMap { $0.max { time($0) < time($1) } }
      for item in newest.sorted(by: { time($0) > time($1) }) { try? await tell(item) }
    case "kdeconnect.sms.request_conversation":
      guard isAllowed else { return }
      let end = packet.int("rangeStartTimestamp") ?? .max
      let all = messages.filter { Self.thread($0) == packet.int("threadID") && time($0) <= end }.sorted { time($0) > time($1) }
      try? await phone.send(Self.packet(Array(all.prefix(Int(packet.int("numberToRequest") ?? 50)))))
    case "kdeconnect.sms.request_attachment":
      guard let name = packet.string("unique_identifier"), let bytes = files[name] else { return }
      try? await phone.send(Packet(type: "kdeconnect.sms.attachment_file", body: ["filename": .string(name)]), payload: bytes)
    case "kdeconnect.sms.request": await send(packet)
    case "kdeconnect.contacts.request_all_uids_timestamps":
      guard !cards.isEmpty else { return }
      var body: [String: JSONValue] = ["uids": .array(cards.keys.sorted().map(JSONValue.string))]
      for id in cards.keys { body[id] = .int(1) }
      try? await phone.send(Packet(type: "kdeconnect.contacts.response_uids_timestamps", body: body))
    case "kdeconnect.contacts.request_vcards_by_uid":
      let ids = (packet.strings("uids") ?? []).filter { cards[$0] != nil }
      var body: [String: JSONValue] = ["uids": .array(ids.map(JSONValue.string))]
      for id in ids { body[id] = .string(cards[id]!) }
      try? await phone.send(Packet(type: "kdeconnect.contacts.response_vcards", body: body))
    default: break
    }
  }

  private static func thread(_ item: [String: JSONValue]) -> Int64 { if case .int(let id)? = item["thread_id"] { id } else { 0 } }

  private func send(_ packet: Packet) async {
    guard let text = packet.string("messageBody"), let number = packet.string("phoneNumber") else { return }
    if case .saysNothing = sending { return }
    let known = messages.first { item in
      guard case .array(let all)? = item["addresses"], all.count == 1, case .object(let one) = all[0], case .string(let address)? = one["address"] else { return false }
      return PhoneNumber.isSame(address, number)
    }
    var item = add(text, in: known.map(Self.thread) ?? 1000 + nextNumber, from: [number], at: Packet.currentID(), type: 4)
    let index = messages.count - 1
    func become(_ type: Int64) async {
      item["type"] = .int(type)
      messages[index] = item
      // The phone tells several times.
      for _ in 0..<2 { try? await tell(item) }
    }
    switch sending {
    case .sends: await become(2)
    case .fails: try? await tell(item); await become(5)
    case .sendsSlowly(let time):
      try? await tell(item)
      try? await Task.sleep(for: time)
      await become(2)
    case .saysNothing: break
    }
  }
}
