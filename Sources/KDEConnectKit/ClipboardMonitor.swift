import Foundation

/// This Mac's clipboard. Only for the main thread: AppKit crashes if several threads use clipboards, even different ones.
@MainActor public protocol Clipboard: Sendable {
  /// Changes whenever something is copied.
  var changeCount: Int { get }
  var access: PasteboardAccess { get }
  /// Looks at the kinds of content first, and reads text only if there is some and it isn't marked private.
  func content() -> PasteboardContent
  /// Whether there is text that `content` would read.
  var hasText: Bool { get }
  /// Reads text also if it is private. Only for when the user has confirmed it.
  func privateText() -> String?
  /// Returns the change count afterwards.
  func write(_ text: String) -> Int
}

/// Exchanges copied text with the devices that take part.
@MainActor public final class ClipboardMonitor {
  private static let interval: Duration = .milliseconds(500)
  /// Some apps copy first and mark it as private a moment later.
  private static let patience: Duration = .milliseconds(100)

  private struct Member {
    let send: @Sendable (Packet) async -> Void
    /// Sends one after another, without a slow device holding up the others.
    var sending: Task<Void, Never>?
  }
  private let pasteboard: any Clipboard
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private var members: [UUID: Member] = [:]
  private var history = ClipboardHistory()
  private var watching: Task<Void, Never>?
  /// The last change we know of, and when nothing newer was there. nil until someone takes part.
  private var known: (count: Int, date: Date)?

  public init(pasteboard: any Clipboard, clock: any Clock<Duration>, now: @escaping @Sendable () -> Date) {
    self.pasteboard = pasteboard
    self.clock = clock
    self.now = now
  }

  /// `key` stands for one connection of a device.
  public func join(_ key: UUID, send: @escaping @Sendable (Packet) async -> Void) {
    // What was copied while nobody took part.
    if known == nil { known = (pasteboard.changeCount, now()) } else { readChange() }
    members[key] = Member(send: send)
    if let (text, timestamp) = history.forConnecting {
      self.send(Packet(type: "kdeconnect.clipboard.connect", body: ["content": .string(text), "timestamp": .int(timestamp)]), to: key)
    }
    if watching == nil { watching = Task { await watch() } }
  }

  public func leave(_ key: UUID) {
    members[key] = nil
    guard members.isEmpty else { return }
    watching?.cancel()
    watching = nil
  }

  public func receive(_ packet: Packet, from key: UUID) {
    guard members[key] != nil, let text = packet.string("content") else { return }
    let time = now()
    // A change that hasn't been read yet counts, whatever it is.
    if let known, pasteboard.changeCount != known.count { _ = history.copied(.nothing, during: min(known.date, time)...time) }
    let isWanted = packet.type == "kdeconnect.clipboard.connect"
      ? history.received(text, copiedAt: packet.int("timestamp") ?? 0, now: time)
      : history.received(text, now: time)
    if isWanted { known = (pasteboard.write(text), time) }
  }

  /// Copies text that a device shared apart from the exchange. It isn't sent on.
  public func place(_ text: String) {
    let time = now()
    history.placed(text, now: time)
    known = (pasteboard.write(text), time)
  }

  private func watch() async {
    while (try? await clock.sleep(for: Self.interval)) != nil {
      guard pasteboard.changeCount != known?.count else {
        known?.date = now()
        continue
      }
      guard (try? await clock.sleep(for: Self.patience)) != nil else { return }
      readChange()
    }
  }

  private func readChange() {
    let count = pasteboard.changeCount, time = now()
    guard let known, count != known.count else { return }
    // Reading without access would make macOS ask the user each time.
    let content = pasteboard.access == .allowed ? pasteboard.content() : .nothing
    // Something else was copied meanwhile, so we can't tell which one this was.
    guard pasteboard.changeCount == count else { return }
    self.known = (count, time)
    guard let text = history.copied(content, during: min(known.date, time)...time) else { return }
    for key in members.keys { send(Packet(type: "kdeconnect.clipboard", body: ["content": .string(text)]), to: key) }
  }

  private func send(_ packet: Packet, to key: UUID) {
    guard let member = members[key] else { return }
    members[key]?.sending = Task {
      await member.sending?.value
      await member.send(packet)
    }
  }
}

/// Takes part in the exchange for one device.
public actor ClipboardHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.clipboard", "kdeconnect.clipboard.connect"]
  public static let sends: Set<String> = receives
  private let monitor: ClipboardMonitor
  private let key = UUID()

  public init(monitor: ClipboardMonitor) { self.monitor = monitor }
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async { await monitor.join(key) { try? await send($0) } }
  public func receive(_ packet: Packet) async { await monitor.receive(packet, from: key) }
  public func disconnected() async { await monitor.leave(key) }
}

/// Only lets the device know that text may come, for when the user sends it by hand. It would ignore it otherwise.
public actor ClipboardButtonHandler: FeatureHandler {
  public static let receives: Set<String> = []
  public static let sends: Set<String> = ["kdeconnect.clipboard"]
  public init() {}
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func receive(_ packet: Packet) {}
  public func disconnected() {}
}
