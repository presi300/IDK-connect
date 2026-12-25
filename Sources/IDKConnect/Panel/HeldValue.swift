import Foundation

/// The value of a slider for something on the phone. What the user does wins over what the phone reports until the
/// phone has had time to follow.
struct HeldValue: Equatable {
  private static let sendInterval = 0.1
  static let patience = 1.5

  private var value: Double?
  private var releasedAt: Date?
  private var lastSent: Date?

  /// Returns the value if it should be sent now.
  mutating func drag(to value: Double, at time: Date) -> Double? {
    self.value = value
    releasedAt = nil
    if let lastSent, time.timeIntervalSince(lastSent) < Self.sendInterval { return nil }
    lastSent = time
    return value
  }

  /// Returns the value to send, which is where the user let go.
  mutating func release(at time: Date) -> Double? {
    guard let value, releasedAt == nil else { return nil }
    releasedAt = time
    lastSent = nil
    return value
  }

  /// The phone has said something new.
  mutating func reported() { if releasedAt != nil { self = HeldValue() } }

  func shown(_ reported: Double, at time: Date) -> Double {
    guard let value else { return reported }
    if let releasedAt, time.timeIntervalSince(releasedAt) > Self.patience { return reported }
    return value
  }
}
