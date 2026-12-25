import Foundation

/// A notification on the phone.
public struct PhoneNotification: Sendable, Equatable, Identifiable {
  public let id: String
  public var appName = "", title = "", text = ""
  /// Whether the phone lets it be dismissed.
  public var isClearable = false
  /// It was there before, or the phone made no sound for it.
  public var isSilent = false
  /// Present if it can be answered.
  public var replyID: String?
  /// Its other buttons, exactly as the phone named them. The phone tells them apart by name.
  public var actions: [String] = []
  public var iconHash: String?
  /// The saved icon.
  public var icon: URL?
  /// When it was sent, if known. Those that were already there may not say.
  public var time: Date?
  /// For the order.
  public var arrived: Date

  public init(id: String, arrived: Date) {
    self.id = id
    self.arrived = arrived
  }
}

/// The notifications the phone has now. It does nothing itself.
public struct NotificationList: Sendable {
  public enum Change: Sendable, Equatable { case none, removed(String), updated(PhoneNotification, showBanner: Bool) }

  private static let most = 100
  private static let prefix = "org.kde.kdeconnect_tp::"

  /// Newest first.
  public private(set) var all: [PhoneNotification] = []

  public init() {}

  public mutating func receive(_ packet: Packet, now: Date) -> Change {
    guard var id = packet.string("id") else { return .none }
    if id.hasPrefix(Self.prefix) { id.removeFirst(Self.prefix.count) }
    guard !id.isEmpty, id.utf8.count <= 1000 else { return .none }
    let index = all.firstIndex { $0.id == id }
    if packet.bool("isCancel") == true {
      // Its banner may still be there even if it isn't in the list.
      if let index { all.remove(at: index) }
      return .removed(id)
    }

    var new = PhoneNotification(id: id, arrived: now)
    new.appName = Self.text(packet, "appName", 300)
    new.title = Self.text(packet, "title", 300)
    new.text = Self.text(packet, "text", 4000)
    if new.title.isEmpty, new.text.isEmpty { new.text = Self.text(packet, "ticker", 4000) }
    guard !new.title.isEmpty || !new.text.isEmpty else { return .none }
    new.isClearable = packet.bool("isClearable") ?? false
    new.isSilent = packet.bool("silent") ?? false
    new.replyID = packet.string("requestReplyId").flatMap { $0.isEmpty ? nil : $0 }
    new.actions = Self.actions(packet)
    new.iconHash = packet.string("payloadHash").flatMap(Self.safeHash)

    let sent = Self.time(packet).map { min($0, now) }
    new.arrived = sent ?? now
    new.time = sent ?? (new.isSilent ? nil : now)

    if let index {
      let old = all[index]
      if old.iconHash == new.iconHash { new.icon = old.icon }
      if (old.title, old.text) == (new.title, new.text) {
        (new.arrived, new.time) = (old.arrived, old.time)
        all[index] = new
        return .updated(new, showBanner: false)
      }
      all.remove(at: index)
    }
    all.insert(new, at: all.firstIndex { $0.arrived <= new.arrived } ?? all.endIndex)
    if all.count > Self.most { all.removeLast(all.count - Self.most) }
    return .updated(new, showBanner: !new.isSilent)
  }

  public mutating func remove(_ id: String) { all.removeAll { $0.id == id } }

  public mutating func setIcon(_ icon: URL, hash: String) {
    for index in all.indices where all[index].iconHash == hash { all[index].icon = icon }
  }

  /// Those that can be pressed. A shortened name couldn't be sent back, so long ones are left out.
  private static func actions(_ packet: Packet) -> [String] {
    var names: [String] = []
    for name in packet.strings("actions") ?? [] where name.utf8.count <= 800 && name.count <= 200 {
      guard !names.contains(name), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      names.append(name)
      if names.count == 3 { break }
    }
    return names
  }

  private static func text(_ packet: Packet, _ key: String, _ longest: Int) -> String {
    let scalars = (packet.string(key) ?? "").unicodeScalars.prefix(longest)
    return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Milliseconds since 1970, as text or a number.
  private static func time(_ packet: Packet) -> Date? {
    guard let milliseconds = packet.string("time").flatMap(Double.init) ?? packet.double("time"), milliseconds > 0, milliseconds.isFinite else { return nil }
    return Date(timeIntervalSince1970: milliseconds / 1000)
  }

  /// The hash becomes a file name, so nothing else is allowed.
  private static func safeHash(_ hash: String) -> String? {
    let isSafe = (1...64).contains(hash.utf8.count) && hash.utf8.allSatisfy { Character(UnicodeScalar($0)).isHexDigit && $0 < 0x80 }
    return isSafe ? hash.lowercased() : nil
  }
}
