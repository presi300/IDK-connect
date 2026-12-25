import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

/// A clipboard of its own, so that no test touches the real one.
final class FakePasteboard: Clipboard {
  private struct State { var count = 10, content = PasteboardContent.nothing, access = PasteboardAccess.allowed, looks = 0, reads = 0, written: [String] = [] }
  private let state = Mutex(State())
  var changeCount: Int { state.withLock { $0.looks += 1; return $0.count } }
  var access: PasteboardAccess { get { state.withLock { $0.access } } set { state.withLock { $0.access = newValue } } }
  func content() -> PasteboardContent { state.withLock { $0.reads += 1; return $0.content } }
  var hasText: Bool { false }
  func privateText() -> String? { nil }
  func write(_ text: String) -> Int {
    state.withLock { state in
      state.count += 1
      state.content = .text(text)
      state.written.append(text)
      return state.count
    }
  }
  /// Another app copies something.
  func copy(_ content: PasteboardContent) { state.withLock { $0.count += 1; $0.content = content } }
  func mark(_ content: PasteboardContent) { state.withLock { $0.content = content } }
  var looks: Int { state.withLock { $0.looks } }
  var reads: Int { state.withLock { $0.reads } }
  var written: [String] { state.withLock { $0.written } }
}

struct ClipboardHistoryTests {
  /// `#expect` can't change a struct.
  private final class History {
    private var value = ClipboardHistory()
    var forConnecting: (text: String, timestamp: Int64)? { value.forConnecting }
    func copied(_ content: PasteboardContent, during time: ClosedRange<Date>) -> String? { value.copied(content, during: time) }
    func received(_ text: String, now: Date) -> Bool { value.received(text, now: now) }
    func received(_ text: String, copiedAt time: Int64, now: Date) -> Bool { value.received(text, copiedAt: time, now: now) }
  }
  private let start = Date(timeIntervalSince1970: 1000)
  private let history = History()

  private func copy(_ content: PasteboardContent, at seconds: Double = 0) -> String? {
    history.copied(content, during: (start + seconds - 0.5)...(start + seconds))
  }

  @Test func limits() {
    let most = String(repeating: "a", count: 1_048_576)
    #expect(copy(.text(most)) == most)
    #expect(copy(.text(most + "a")) == nil && history.forConnecting == nil)
    #expect(copy(.text(String(repeating: "👋", count: 262_145))) == nil)
    #expect(copy(.text("")) == nil && copy(.nothing) == nil)
    #expect(!history.received("", now: start))
  }

  @Test func neverSendsPrivateText() {
    #expect(copy(.text("open")) == "open")
    #expect(copy(.privateText) == nil && history.forConnecting == nil)
  }

  @Test func connectTakesOnlyNewer() {
    #expect(!history.received("x", copiedAt: 2_000_000, now: start + 5), "no change seen yet")
    _ = copy(.text("mine"))
    for old: Int64 in [-1, 0, 1, 999_000, 1_000_000] { #expect(!history.received("x", copiedAt: old, now: start + 5)) }
    #expect(history.received("newer", copiedAt: 1_000_001, now: start + 5))
    #expect(history.received("wrong clock", copiedAt: 9_000_000, now: start + 5))
    #expect(!history.received("x", copiedAt: 1_004_000, now: start + 6), "the wrong clock counted as now")
  }

  @Test func privateTextIsNotOverwrittenByOlder() {
    _ = copy(.privateText)
    #expect(!history.received("old", copiedAt: 999_900, now: start + 1))
    #expect(history.received("new", copiedAt: 1_000_100, now: start + 1))
  }

  /// Copied some time while nobody was looking: neither side may lose something newer.
  @Test func unsureWhenItWasCopied() {
    _ = history.copied(.text("mine"), during: start...(start + 100))
    #expect(history.forConnecting?.timestamp == 1_000_000)
    #expect(!history.received("x", copiedAt: 1_050_000, now: start + 100))
  }

  /// Such as a password copied right after.
  @Test func ownTextComingBackReplacesNothing() {
    _ = copy(.text("mine"))
    _ = copy(.privateText, at: 1)
    #expect(!history.received("mine", now: start + 2))
    #expect(history.received("mine", now: start + 60), "the user may want it back")
  }

  @Test func textFromADeviceStaysHere() {
    _ = copy(.text("mine"))
    #expect(history.received("theirs", now: start + 1) && history.forConnecting == nil)
    #expect(!history.received("theirs", now: start + 2), "it is already there")
    #expect(copy(.text("theirs"), at: 3) == "theirs", "copied again here")
    #expect(history.forConnecting?.text == "theirs")
  }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ClipboardMonitorTests {
  private final class Phone: Sendable {
    let key = UUID()
    let packets = Mutex<[Packet]>([])
    var got: [String] { packets.withLock { $0.compactMap { $0.string("content") } } }
  }
  private let pasteboard = FakePasteboard()
  private let clock = ManualClock()
  private let monitor: ClipboardMonitor
  private let phone = Phone(), other = Phone()

  init() { monitor = ClipboardMonitor(pasteboard: pasteboard, clock: clock, now: { [clock] in clock.date }) }

  private func join(_ phone: Phone) { monitor.join(phone.key) { packet in phone.packets.withLock { $0.append(packet) } } }

  /// Until the next look at the clipboard, and the short wait before reading.
  private func look() async throws {
    try await clock.waitForSleeper(.milliseconds(500))
    clock.advance(by: .milliseconds(500))
    try await eventually("looked") {
      if clock.isSleeping(for: .milliseconds(100)) { clock.advance(by: .milliseconds(100)) }
      return clock.isSleeping(for: .milliseconds(500))
    }
  }
  private func copy(_ content: PasteboardContent) async throws {
    pasteboard.copy(content)
    try await look()
  }
  private func clipboard(_ text: String) -> Packet { Packet(type: "kdeconnect.clipboard", body: ["content": .string(text)]) }

  @Test func sendsNewTextOnce() async throws {
    pasteboard.copy(.text("before"))
    join(phone)
    try await look()
    #expect(phone.got.isEmpty && pasteboard.reads == 0, "existing text is not sent")
    try await copy(.text("new"))
    try await look()
    try await eventually("sent") { !phone.got.isEmpty }
    #expect(phone.got == ["new"] && phone.packets.withLock { $0.first?.type } == "kdeconnect.clipboard")
    monitor.leave(phone.key)
  }

  @Test func sendsToEveryDevice() async throws {
    join(phone)
    join(other)
    try await copy(.text("new"))
    try await eventually("sent") { phone.got == ["new"] && other.got == ["new"] }
  }

  @Test func neverSendsPrivateText() async throws {
    join(phone)
    try await copy(.privateText)
    join(other)
    try await copy(.text("open"))
    try await eventually("sent") { phone.got == ["open"] && other.got == ["open"] }
  }

  /// Some apps copy first and mark it as private a moment later.
  @Test func waitsForThePrivateMark() async throws {
    join(phone)
    try await clock.waitForSleeper(.milliseconds(500))
    pasteboard.copy(.text("password"))
    clock.advance(by: .milliseconds(500))
    try await clock.waitForSleeper(.milliseconds(100))
    #expect(pasteboard.reads == 0)
    pasteboard.mark(.privateText)
    clock.advance(by: .milliseconds(100))
    try await copy(.text("open"))
    try await eventually("sent") { !phone.got.isEmpty }
    #expect(phone.got == ["open"])
  }

  @Test func doesNotEcho() async throws {
    join(phone)
    join(other)
    monitor.receive(clipboard("theirs"), from: phone.key)
    #expect(pasteboard.written == ["theirs"])
    try await look()
    try await look()
    #expect(phone.got.isEmpty && other.got.isEmpty && pasteboard.reads == 0)
    try await copy(.text("theirs"))
    try await eventually("copied by the user") { phone.got == ["theirs"] && other.got == ["theirs"] }
  }

  @Test func bothCopyAtOnce() async throws {
    join(phone)
    try await copy(.text("mine"))
    try await eventually("sent") { phone.got == ["mine"] }
    monitor.receive(clipboard("theirs"), from: phone.key)
    monitor.receive(clipboard("mine"), from: phone.key)
    for _ in 0..<3 { try await look() }
    #expect(phone.got == ["mine"] && pasteboard.written == ["theirs", "mine"])
  }

  /// A copy that hasn't been looked at yet is newer than anything a connecting phone had.
  @Test func unseenCopyWinsOverConnect() async throws {
    join(phone)
    try await copy(.text("first"))
    clock.advance(by: .milliseconds(200))
    pasteboard.copy(.text("second"))
    let old = Packet(type: "kdeconnect.clipboard.connect", body: ["content": .string("old"), "timestamp": .int(Int64(clock.date.timeIntervalSince1970 * 1000) + 5000)])
    monitor.receive(old, from: phone.key)
    #expect(pasteboard.written.isEmpty)
    clock.advance(by: .milliseconds(300))
    try await eventually("sent") {
      if clock.isSleeping(for: .milliseconds(100)) { clock.advance(by: .milliseconds(100)) }
      return phone.got == ["first", "second"]
    }
  }

  @Test func ignoresNonsense() async throws {
    join(phone)
    try await copy(.text("mine"))
    monitor.receive(Packet(type: "kdeconnect.clipboard"), from: phone.key)
    monitor.receive(Packet(type: "kdeconnect.clipboard.connect", body: ["content": .string("x")]), from: phone.key)
    monitor.receive(clipboard("x"), from: UUID())
    #expect(pasteboard.written.isEmpty)
  }

  @Test func sendsConnectOnlyAfterAChange() async throws {
    join(phone)
    try await copy(.text("mine"))
    join(other)
    try await eventually("told") { !other.got.isEmpty }
    let packet = try #require(other.packets.withLock { $0.first })
    #expect(packet.type == "kdeconnect.clipboard.connect" && packet.string("content") == "mine")
    let age = clock.date.timeIntervalSince1970 * 1000 - Double(try #require(packet.int("timestamp")))
    #expect((0...1200).contains(age))
    #expect(phone.got == ["mine"])
  }

  @Test func copiesWhileDisconnectedAreToldOnReturn() async throws {
    join(phone)
    try await look()
    monitor.leave(phone.key)
    let left = clock.date
    clock.advance(by: .seconds(600))
    pasteboard.copy(.text("meanwhile"))
    clock.advance(by: .seconds(600))
    join(phone)
    try await eventually("told") { phone.got == ["meanwhile"] }
    let packet = try #require(phone.packets.withLock { $0.first })
    #expect(packet.type == "kdeconnect.clipboard.connect")
    #expect(Date(timeIntervalSince1970: Double(packet.int("timestamp") ?? 0) / 1000) <= left)
  }

  @Test func watchesOnlyWhileSomeoneListens() async throws {
    try await Task.sleep(for: .milliseconds(20))
    #expect(pasteboard.looks == 0)
    join(phone)
    try await clock.waitForSleeper(.milliseconds(500))
    monitor.leave(phone.key)
    try await Task.sleep(for: .milliseconds(20))
    let looks = pasteboard.looks
    #expect(looks > 0)
    clock.advance(by: .seconds(5))
    try await Task.sleep(for: .milliseconds(20))
    #expect(pasteboard.looks == looks)
  }

  @Test(arguments: [PasteboardAccess.mustAsk, .denied]) func pausesWithoutAccess(access: PasteboardAccess) async throws {
    pasteboard.access = access
    join(phone)
    try await copy(.text("not read"))
    #expect(pasteboard.reads == 0)
    monitor.receive(clipboard("theirs"), from: phone.key)
    #expect(pasteboard.written == ["theirs"])
    try await copy(.text("not read either"))
    pasteboard.access = .allowed
    try await look()
    #expect(phone.got.isEmpty && pasteboard.reads == 0)
    try await copy(.text("later"))
    try await eventually("sent") { phone.got == ["later"] }
  }

  /// The handler of an old connection may finish after the new one has started.
  @Test func handlersTakePart() async throws {
    let old = ClipboardHandler(monitor: monitor), new = ClipboardHandler(monitor: monitor)
    let sent = Phone()
    await old.connected { _ in }
    await new.connected { packet in sent.packets.withLock { $0.append(packet) } }
    await old.disconnected()
    try await copy(.text("mine"))
    try await eventually("sent") { sent.got == ["mine"] }
    await new.receive(clipboard("theirs"))
    #expect(pasteboard.written == ["theirs"])
    await new.disconnected()
    await new.receive(clipboard("late"))
    #expect(pasteboard.written == ["theirs"])
  }
}
