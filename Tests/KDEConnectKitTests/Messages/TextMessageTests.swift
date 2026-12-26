import Foundation
import KDEConnectKit
import Testing

/// A message as the device sends it.
func smsItem(_ id: Int64 = 1, in conversation: Int64 = 7, at date: Int64 = 1_700_000_000_123, type: Int64 = 1, read: Int64 = 1, sim: Int64? = 2,
             from addresses: [String] = ["+359888123456"], text: String = "Hello", extra: [String: JSONValue] = [:]) -> JSONValue {
  var item: [String: JSONValue] = [
    "_id": .int(id), "thread_id": .int(conversation), "date": .int(date), "type": .int(type), "read": .int(read), "event": .int(1), "body": .string(text),
    "addresses": .array(addresses.map { .object(["address": .string($0)]) })]
  if let sim { item["sub_id"] = .int(sim) }
  return .object(item.merging(extra) { $1 })
}
func smsPacket(_ items: [JSONValue], version: Int64 = 2) -> Packet { Packet(type: "kdeconnect.sms.messages", body: ["version": .int(version), "messages": .array(items)]) }
func sms(_ id: Int64 = 1, in conversation: Int64 = 7, at date: Int64 = 1_700_000_000_123, type: Int64 = 1, read: Int64 = 1, sim: Int64? = 2,
         from addresses: [String] = ["+359888123456"], text: String = "Hello", extra: [String: JSONValue] = [:]) -> TextMessage {
  TextMessage.all(in: smsPacket([smsItem(id, in: conversation, at: date, type: type, read: read, sim: sim, from: addresses, text: text, extra: extra)]))[0]
}

@Suite struct TextMessageTests {
  @Test func brokenDates() {
    for date in [Int64.max, .min, -1, 9_000_000_000_000] { #expect(TextMessage.all(in: smsPacket([smsItem(1, at: date), smsItem(2)])).map(\.id.number) == [2]) }
  }
  @Test func readsEverything() {
    let message = sms(5, from: ["+359888123456", "Bank"], text: "Hi\nthere")
    #expect(message.id == .init(conversation: 7, number: 5, time: 1_700_000_000_123))
    #expect(message.addresses == ["+359888123456", "Bank"])
    #expect(message.text == "Hi\nthere")
    #expect(message.sim == 2)
    #expect(message.date.timeIntervalSince1970 == 1_700_000_000.123)
    #expect(message.files.isEmpty)
  }

  @Test(arguments: [(1, .received), (2, .sent), (3, .draft), (4, .sending), (6, .sending), (5, .failed), (0, .other), (99, .other)] as [(Int64, TextMessage.State)])
  func states(type: Int64, state: TextMessage.State) { #expect(sms(type: type).state == state) }

  @Test func onlyReceivedOnesAreUnread() {
    #expect(sms(type: 1, read: 0).isUnread)
    #expect(!sms(type: 1, read: 1).isUnread)
    #expect(!sms(type: 2, read: 0).isUnread)
  }

  @Test func numbersMayBeText() {
    let message = sms(extra: ["_id": .string("12"), "date": .string("1700000000456"), "type": .string("2"), "thread_id": .string("9")])
    #expect(message.id == .init(conversation: 9, number: 12, time: 1_700_000_000_456))
    #expect(message.state == .sent)
  }

  @Test func simsWithoutANumberAreNone() {
    for sim in [0, -1, nil] as [Int64?] { #expect(sms(sim: sim).sim == nil) }
  }

  @Test(arguments: ["_id", "thread_id", "date"]) func brokenOnesAreLeftOut(field: String) {
    let all = TextMessage.all(in: smsPacket([smsItem(extra: [field: .null]), .string("nonsense"), smsItem(2)]))
    #expect(all.map(\.id.number) == [2])
  }

  @Test func files() {
    let files: JSONValue = .array([
      .object(["part_id": .int(3), "mime_type": .string("image/jpeg"), "unique_identifier": .string("PART_1"), "encoded_thumbnail": .string("AQID\nBA==")]),
      .object(["part_id": .int(4), "mime_type": .string("audio/amr"), "unique_identifier": .string("PART_2")]),
      .object(["part_id": .int(5), "mime_type": .string("image/png"), "unique_identifier": .string("PART_3"), "encoded_thumbnail": .string("%%%")]),
      .object(["mime_type": .string("image/png")])])
    let all = sms(text: "", extra: ["attachments": files, "body": .null]).files
    #expect(all.map(\.part) == [3, 4, 5])
    #expect(all.map(\.kind) == ["image/jpeg", "audio/amr", "image/png"])
    #expect(all.map(\.name) == ["PART_1", "PART_2", "PART_3"])
    #expect(all[0].preview == [1, 2, 3, 4])
    #expect(all[1].preview == nil && all[2].preview == nil)
  }

  @Test func wholeSecondsMayBeMMS() {
    #expect(sms(at: 1_700_000_000_123).isCertainlySMS)
    #expect(!sms(at: 1_700_000_000_000).isCertainlySMS)
  }

  @Test func otherPacketsGiveNothing() {
    #expect(TextMessage.all(in: smsPacket([smsItem()], version: 1)).isEmpty)
    #expect(TextMessage.all(in: Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .string("x")])).isEmpty)
  }
}
