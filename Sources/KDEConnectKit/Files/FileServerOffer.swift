/// Why a device's files aren't there.
public enum FilesProblem: Error, Equatable, Sendable {
  case notConnected
  /// Its app has no such feature, or it is switched off there.
  case notOffered
  /// In the device's own words, such as a missing permission.
  case refused(String)
  /// The device is connected, but says nothing. So it does when its part for files is switched off.
  case noAnswer
  case badOffer, wrongKey, loginFailed, unreachable, lost, timedOut
  /// The file changed each time it was read.
  case keepsChanging
}

/// How to reach the device's files, as it says. Everything in it is checked, since it becomes part of a command.
public struct FileServerOffer: Sendable, Equatable {
  public struct Storage: Sendable, Equatable {
    public let path: String
    /// Fit for a folder, and no other storage has it.
    public let name: String

    public init(path: String, name: String) {
      self.path = path
      self.name = name
    }
  }

  public let port: Int
  public let user: String
  public let password: String
  public let storages: [Storage]
  private static let longestReason = 300, longestUser = 64, longestPassword = 1024, longestPath = 1024, mostStorages = 32

  public init(_ packet: Packet) throws {
    if case .string(let reason)? = packet.body["errorMessage"] {
      let visible = reason.unicodeScalars.filter { $0.properties.generalCategory != .control && !turnsText($0) }
      throw FilesProblem.refused(String(String(String.UnicodeScalarView(visible)).prefix(Self.longestReason)))
    }
    guard case .int(let port)? = packet.body["port"], (1...65535).contains(port),
          case .string(let user)? = packet.body["user"], Self.isUser(user),
          case .string(let password)? = packet.body["password"], !password.isEmpty, password.utf8.count <= Self.longestPassword,
          !password.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { throw FilesProblem.badOffer }
    self.port = Int(port)
    self.user = user
    self.password = password
    storages = try Self.storages(packet.body)
  }

  private static func isUser(_ user: String) -> Bool {
    guard !user.hasPrefix("-"), (1...longestUser).contains(user.utf8.count) else { return false }
    return user.utf8.allSatisfy { byte in
      switch byte {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"): true
      default: false
      }
    }
  }

  private static func storages(_ body: [String: JSONValue]) throws -> [Storage] {
    guard let list = body["multiPaths"] else {
      guard case .string(let path)? = body["path"] else { throw FilesProblem.badOffer }
      return [Storage(path: try checked(path), name: "Storage")]
    }
    guard case .array(let paths) = list, case .array(let names)? = body["pathNames"], (1...mostStorages).contains(paths.count), names.count >= paths.count else { throw FilesProblem.badOffer }
    let all = try zip(paths, names).map { path, name in
      guard case .string(let path) = path, case .string(let name) = name else { throw FilesProblem.badOffer }
      return (path: try checked(path), name: receivedName(name))
    }
    var used: Set<String> = []
    // One that is inside another can be reached there. The same path twice counts once.
    return all.enumerated().filter { index, storage in
      !all.enumerated().contains { other, outer in Array(storage.path.utf8).starts(with: Array((outer.path + "/").utf8)) || (outer.path == storage.path && other < index) }
    }.map { _, storage in
      var name = storage.name, number = 1
      while !used.insert(name.lowercased()).inserted {
        number += 1
        name = numbered(storage.name, number)
      }
      return Storage(path: storage.path, name: name)
    }
  }

  private static func checked(_ raw: String) throws -> String {
    // Compared as bytes: an accent after a slash makes the two another character.
    var bytes = Array(raw.utf8)
    if bytes.count > 1, bytes.last == UInt8(ascii: "/") { bytes.removeLast() }
    guard bytes.first == UInt8(ascii: "/"), bytes.count <= longestPath, !bytes.contains(0) else { throw FilesProblem.badOffer }
    let parts = bytes.dropFirst().split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && Array($0) != Array(".".utf8) && Array($0) != Array("..".utf8) }) else { throw FilesProblem.badOffer }
    return String(decoding: bytes, as: UTF8.self)
  }
}
