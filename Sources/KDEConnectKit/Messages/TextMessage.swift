import Foundation

/// An SMS or MMS on the device.
public struct TextMessage: Sendable, Equatable, Identifiable {
  /// SMS and MMS are numbered apart from each other, so the number alone can mean two messages.
  public struct ID: Hashable, Sendable {
    public let conversation, number, time: Int64
    public init(conversation: Int64, number: Int64, time: Int64) { (self.conversation, self.number, self.time) = (conversation, number, time) }
  }
  public enum State: Sendable, Equatable { case received, sent, draft, sending, failed, other }
  public struct File: Sendable, Equatable {
    /// What the device calls it.
    public let part: Int64
    public let name: String
    /// Such as "image/jpeg".
    public let kind: String
    public let preview: [UInt8]?
  }

  public let id: ID
  /// Everyone in the conversation, as far as the message tells. For one that was received, the sender is the first.
  public let addresses: [String]
  public let text: String
  public let state: State
  public let isUnread: Bool
  public let sim: Int64?
  public let files: [File]

  public var date: Date { Date(timeIntervalSince1970: Double(id.time) / 1000) }
  /// The device knows the time of an MMS only to the second.
  public var isCertainlySMS: Bool { id.time % 1000 != 0 }

  /// Until the year 2100. Anything else is broken, and would stay at the end of its conversation for good.
  private static let times: Range<Int64> = 0..<4_102_444_800_000

  /// What can't be read is left out.
  public static func all(in packet: Packet) -> [TextMessage] {
    guard packet.int("version") == 2, case .array(let items)? = packet.body["messages"] else { return [] }
    return items.compactMap(TextMessage.init)
  }

  private init?(_ item: JSONValue) {
    guard let number = item.number("_id"), let conversation = item.number("thread_id"), let time = item.number("date"), Self.times.contains(time) else { return nil }
    id = ID(conversation: conversation, number: number, time: time)
    addresses = item.list("addresses").compactMap { $0.text("address") }.filter { !$0.isEmpty }
    text = item.text("body") ?? ""
    state = switch item.number("type") {
    case 1: .received
    case 2: .sent
    case 3: .draft
    case 4, 6: .sending
    case 5: .failed
    default: .other
    }
    isUnread = state == .received && item.number("read") == 0
    sim = item.number("sub_id").flatMap { $0 > 0 ? $0 : nil }
    files = item.list("attachments").compactMap { file in
      guard let part = file.number("part_id"), let name = file.text("unique_identifier") else { return nil }
      let preview = file.text("encoded_thumbnail").flatMap { Data(base64Encoded: $0.filter { !$0.isWhitespace }) }.map(Array.init)
      return File(part: part, name: name, kind: (file.text("mime_type") ?? "").lowercased(), preview: preview?.isEmpty == false ? preview : nil)
    }
  }
}

private extension JSONValue {
  func value(_ key: String) -> JSONValue? { if case .object(let all) = self { all[key] } else { nil } }
  func text(_ key: String) -> String? { if case .string(let text)? = value(key) { text } else { nil } }
  func list(_ key: String) -> [JSONValue] { if case .array(let all)? = value(key) { all } else { [] } }
  func number(_ key: String) -> Int64? {
    switch value(key) {
    case .int(let number)?: number
    case .string(let text)?: Int64(text)
    default: nil
    }
  }
}
