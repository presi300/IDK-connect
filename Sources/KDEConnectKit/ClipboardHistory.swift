import Foundation

/// Whether macOS lets us read what other apps have copied.
public enum PasteboardAccess: Sendable { case allowed, mustAsk, denied }

public enum PasteboardContent: Sendable, Equatable {
  case text(String)
  /// Marked by the app it came from, such as a password manager.
  case privateText
  /// Nothing we can send, such as a picture or files.
  case nothing
}

/// What is on this Mac's clipboard and since when, as far as we know. It decides what is sent and what is taken, and does nothing itself.
public struct ClipboardHistory: Sendable {
  /// In bytes.
  public static let limit = 1_048_576

  /// The text that is on the clipboard, if it may be sent.
  private var text: String?
  private var isFromDevice = false
  /// What was sent last, and when.
  private var sent: (text: String, date: Date)?
  /// When it changed, somewhere between two looks. nil until the first change, since macOS doesn't say how old anything is.
  private var changed: ClosedRange<Date>?

  public init() {}

  /// Something was copied on this Mac. Returns the text to send.
  public mutating func copied(_ content: PasteboardContent, during time: ClosedRange<Date>) -> String? {
    changed = time
    isFromDevice = false
    text = if case .text(let new) = content, Self.isSendable(new) { new } else { nil }
    if let text { sent = (text, time.upperBound) }
    return text
  }

  /// For text that the user has sent here on purpose. It counts like any other text from a device.
  public mutating func placed(_ new: String, now: Date) { _ = take(new, at: now) }

  /// Something was just copied on a device. Returns whether to put it on this Mac's clipboard.
  public mutating func received(_ new: String, now: Date) -> Bool {
    // Our own text coming straight back must not replace what was copied here since.
    if let sent, sent.text == new, !isFromDevice, now.timeIntervalSince(sent.date) < 5 { return false }
    return take(new, at: now)
  }

  /// What a device had when it connected. Taken only if it is certainly newer than what is here.
  public mutating func received(_ new: String, copiedAt milliseconds: Int64, now: Date) -> Bool {
    guard milliseconds > 0, let changed else { return false }
    // If it lies in the future, the device's clock is ahead.
    let time = min(Date(timeIntervalSince1970: Double(milliseconds) / 1000), now)
    guard time > changed.upperBound else { return false }
    return take(new, at: time)
  }

  /// What to tell a device that connects. Not what another device sent, and not how old if we don't know.
  public var forConnecting: (text: String, timestamp: Int64)? {
    guard let text, let changed, !isFromDevice else { return nil }
    return (text, Int64(changed.lowerBound.timeIntervalSince1970 * 1000))
  }

  private mutating func take(_ new: String, at time: Date) -> Bool {
    guard !new.isEmpty, new != text else { return false }
    text = new
    isFromDevice = true
    changed = time...time
    return true
  }

  public static func isSendable(_ text: String) -> Bool { !text.isEmpty && text.utf8.count <= limit }
}
