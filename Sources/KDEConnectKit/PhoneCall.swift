import Foundation

public struct PhoneCall: Equatable, Sendable {
  public enum Phase: Sendable { case ringing, talking }
  public let phase: Phase
  /// A name or a number, nil if unknown.
  public let caller: String?

  public init(phase: Phase, caller: String?) {
    self.phase = phase
    self.caller = caller
  }
}

/// Follows the calls of one phone. It does nothing itself.
public struct CallTracker: Sendable {
  public enum Change: Equatable, Sendable {
    case none, started(PhoneCall), answered(PhoneCall), ended(PhoneCall)
    /// Missed or declined. The phone can't say which.
    case endedUnanswered(caller: String?)
  }

  public private(set) var call: PhoneCall?

  public init() {}

  public mutating func receive(_ packet: Packet) -> Change {
    guard Self.isAboutCall(packet) else { return .none }
    let old = call
    if Self.isOver(packet) {
      // The phone says this only once it has no call at all, whichever it names.
      call = nil
      return old.map { .ended($0) } ?? .none
    }
    let caller = Self.caller(packet)
    switch packet.string("event") {
    case "ringing":
      // The phone may ring first and find out who it is a moment later.
      if let old, old.phase == .ringing, caller == nil || caller == old.caller { return .none }
      let new = PhoneCall(phase: .ringing, caller: caller)
      call = new
      return .started(new)
    case "talking":
      if old?.phase == .talking { return .none }
      let new = PhoneCall(phase: .talking, caller: caller ?? old?.caller)
      call = new
      return old == nil ? .started(new) : .answered(new)
    default:
      // While talking, it was another call that was missed.
      if old?.phase == .ringing { call = nil }
      return .endedUnanswered(caller: caller)
    }
  }

  public mutating func reset() { call = nil }

  /// The same packets also tell about text messages.
  private static func isAboutCall(_ packet: Packet) -> Bool { ["ringing", "talking", "missedCall"].contains(packet.string("event")) }

  /// Whether the phone says that its call is over.
  static func isOver(_ packet: Packet) -> Bool { isAboutCall(packet) && packet.bool("isCancel") == true }

  private static func caller(_ packet: Packet) -> String? {
    for key in ["contactName", "phoneNumber"] {
      // Nobody's name is this long, and there may be a megabyte of it.
      let scalars = (packet.string(key) ?? "").unicodeScalars.prefix(1000).map { CharacterSet.newlines.contains($0) || $0 == "\t" ? " " : $0 }
      let visible = scalars.filter { $0.properties.generalCategory != .control && !turnsText($0) }
      let name = String(String.UnicodeScalarView(visible).description.trimmingCharacters(in: .whitespaces).prefix(100))
      if !name.isEmpty { return name }
    }
    return nil
  }
}
