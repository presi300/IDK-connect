import Foundation

public enum PacketError: Error, Equatable {
  case malformed, missingType, tooLarge, tooMuchQueued
}

public enum PacketLimit {
  public static let identity = 8_192
  public static let unpaired = 65_536
  public static let paired = 33_554_432

  /// How many bytes may wait to be handled when single packets may have `limit`.
  static func queue(for limit: Int) -> Int { max(8 * unpaired, 2 * limit) }
}

/// One KDE Connect message: a single line of JSON.
public struct Packet: Sendable, Equatable {
  public var id: Int64
  public var type: String
  public var body: [String: JSONValue]
  public var payloadSize: Int64?
  public var payloadPort: Int?

  public init(type: String, body: [String: JSONValue] = [:], id: Int64 = Packet.currentID()) {
    self.id = id
    self.type = type
    self.body = body
  }

  /// Milliseconds since 1970.
  public static func currentID() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  /// One line, ending in a newline.
  public func encoded() throws -> [UInt8] {
    var object: [String: JSONValue] = ["id": .int(id), "type": .string(type), "body": .object(body)]
    if let payloadSize { object["payloadSize"] = .int(payloadSize) }
    if let payloadPort { object["payloadTransferInfo"] = .object(["port": .int(Int64(payloadPort))]) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return Array(try encoder.encode(JSONValue.object(object))) + [0x0A]
  }

  /// Decodes one line, without its newline.
  public static func decode(_ line: [UInt8]) throws -> Packet {
    guard case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: Data(line)) else {
      throw PacketError.malformed
    }
    guard case .string(let type)? = object["type"] else { throw PacketError.missingType }

    var body: [String: JSONValue] = [:]
    switch object["body"] {
    case .object(let value)?: body = value
    case nil, .null?: break
    default: throw PacketError.malformed
    }

    var id: Int64 = 0
    switch object["id"] {
    case .int(let value)?: id = value
    case .string(let value)?: id = Int64(value) ?? 0
    default: break
    }

    var packet = Packet(type: type, body: body, id: id)
    if case .int(let size)? = object["payloadSize"] { packet.payloadSize = size }
    if case .object(let info)? = object["payloadTransferInfo"], case .int(let port)? = info["port"] {
      packet.payloadPort = Int(port)
    }
    return packet
  }

  public func string(_ key: String) -> String? {
    if case .string(let value)? = body[key] { value } else { nil }
  }

  /// Android sends some of them as text.
  public func bool(_ key: String) -> Bool? {
    switch body[key] {
    case .bool(let value): value
    case .string("true"): true
    case .string("false"): false
    default: nil
    }
  }

  public func int(_ key: String) -> Int64? {
    if case .int(let value)? = body[key] { value } else { nil }
  }

  public func double(_ key: String) -> Double? {
    switch body[key] {
    case .double(let value)?: value
    case .int(let value)?: Double(value)
    default: nil
    }
  }

  /// The strings in an array, skipping anything that isn't one.
  public func strings(_ key: String) -> [String]? {
    guard case .array(let values)? = body[key] else { return nil }
    return values.compactMap { if case .string(let value) = $0 { value } else { nil } }
  }
}
