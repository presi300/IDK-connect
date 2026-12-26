import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

struct FileServerOfferTests {
  private static let good: [String: JSONValue] = [
    "ip": .string("192.0.2.9"), "port": .int(1740), "user": .string("kdeconnect"), "password": .string("abc DEF 123"), "path": .string("/"),
    "multiPaths": .array([.string("/storage/emulated/0"), .string("/storage/1A2B-3C4D")]), "pathNames": .array([.string("Internal storage"), .string("SD card")]),
  ]
  private static func packet(_ changes: [String: JSONValue?] = [:]) -> Packet {
    var body = good
    for (key, value) in changes { body[key] = value }
    return Packet(type: "kdeconnect.sftp", body: body)
  }

  @Test func readsAnOffer() throws {
    let offer = try FileServerOffer(Self.packet())
    #expect(offer.port == 1740 && offer.user == "kdeconnect" && offer.password == "abc DEF 123")
    #expect(offer.storages == [.init(path: "/storage/emulated/0", name: "Internal storage"), .init(path: "/storage/1A2B-3C4D", name: "SD card")])
  }

  @Test func usesThePathWithoutStorages() throws {
    let offer = try FileServerOffer(Self.packet(["multiPaths": nil, "pathNames": nil, "path": .string("/storage/emulated/0/")]))
    #expect(offer.storages == [.init(path: "/storage/emulated/0", name: "Storage")])
  }

  /// They become folders in Finder.
  @Test func storageNamesAreFitForFolders() throws {
    let offer = try FileServerOffer(Self.packet(["pathNames": .array([.string("../a/b\u{202E}"), .string("../a/b")])]))
    #expect(offer.storages.map(\.name) == ["b", "b 2"])
  }

  /// Older phones list a folder inside a storage as another one.
  @Test func storagesInsideOthersAreLeftOut() throws {
    let offer = try FileServerOffer(Self.packet(["multiPaths": .array([.string("/All/DCIM"), .string("/All"), .string("/All2")]), "pathNames": .array([.string("Camera"), .string("All"), .string("Other")])]))
    #expect(offer.storages.map(\.path) == ["/All", "/All2"])
  }

  @Test func keepsTheRefusal() {
    #expect(throws: FilesProblem.refused("No permission")) { try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["errorMessage": .string("No\u{7} permission\n")])) }
    #expect(throws: FilesProblem.refused(String(repeating: "a", count: 300))) {
      try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["errorMessage": .string(String(repeating: "a", count: 5000))]))
    }
  }

  private typealias Change = [String: JSONValue?]
  private static func with(_ key: String, _ value: JSONValue?) -> Change { [key: value] }
  private static func path(_ path: String) -> Change { with("multiPaths", .array([.string(path), .string("/b")])) }
  private static func texts(_ texts: [String]) -> JSONValue { .array(texts.map { .string($0) }) }
  private static let ports: [Change] = [with("port", .int(0)), with("port", .int(65536)), with("port", nil), with("port", .string("1740"))]
  private static let users: [Change] = ["-oProxyCommand=x", "a b", "", String(repeating: "a", count: 65)].map { with("user", .string($0)) } + [with("user", nil)]
  private static let passwords: [Change] = ["", "a\nb", "a\0b", String(repeating: "a", count: 1025)].map { with("password", .string($0)) } + [with("password", nil)]
  private static let paths: [Change] = ["storage", "/", "/data/../..", "/a/./b", "/a//b", "/a\0"].map(path)
  private static let lists: [Change] = [
    with("multiPaths", .array([.int(1), .string("/b")])), with("pathNames", texts(["Only one"])),
    ["multiPaths": texts((0..<33).map { "/\($0)" }), "pathNames": texts((0..<33).map { "\($0)" })], ["multiPaths": nil, "path": .string("/")],
  ]

  @Test(arguments: ports + users + passwords + paths + lists)
  private func rejectsBadOffers(_ changes: Change) {
    #expect(throws: FilesProblem.badOffer) { try FileServerOffer(Self.packet(changes)) }
  }

  // MARK: Asking

  private final class Sent: Sendable {
    let packets = Mutex<[Packet]>([])
    var count: Int { packets.withLock { $0.count } }
  }
  private func handler(_ clock: ManualClock = .init(), sent: Sent, onStop: @escaping @Sendable () async -> Void = {}) async -> FilesHandler {
    let handler = FilesHandler(clock: clock, onStop: onStop)
    await handler.connected { packet in sent.packets.withLock { $0.append(packet) } }
    return handler
  }

  @Test func asksOnce() async throws {
    let sent = Sent(), handler = await handler(sent: sent)
    let first = Task { try await handler.offer(within: .seconds(10)) }
    let second = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("both wait") { await handler.waiting == 2 }
    await handler.receive(Self.packet())
    let offers = try await [first.value, second.value]
    #expect(offers.map(\.port) == [1740, 1740])
    #expect(sent.packets.withLock { $0 } .map(\.type) == ["kdeconnect.sftp.request"] && sent.packets.withLock { $0.first?.body } == ["startBrowsing": .bool(true)])
    // An offer is used once, because the password is new each time.
    let third = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("asked again") { sent.count == 2 }
    await handler.receive(Self.packet(["port": .int(1741)]))
    #expect(try await third.value.port == 1741)
  }

  @Test func aRefusalReachesTheOneWhoAsked() async throws {
    let handler = await handler(sent: Sent())
    let offer = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("waits") { await handler.waiting == 1 }
    await handler.receive(Packet(type: "kdeconnect.sftp", body: ["errorMessage": .string("No permission")]))
    await #expect(throws: FilesProblem.refused("No permission")) { try await offer.value }
  }

  @Test func givesUpAfterTheTime() async throws {
    let clock = ManualClock(), handler = await handler(clock, sent: Sent())
    let offer = Task { try await handler.offer(within: .seconds(10)) }
    try await clock.waitForSleeper(.seconds(10))
    clock.advance(by: .seconds(10))
    await #expect(throws: FilesProblem.timedOut) { try await offer.value }
    #expect(await handler.waiting == 0)
  }

  @Test func disconnectingEndsTheWait() async throws {
    let handler = await handler(sent: Sent())
    let offer = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("waits") { await handler.waiting == 1 }
    await handler.disconnected()
    await #expect(throws: FilesProblem.notConnected) { try await offer.value }
    await #expect(throws: FilesProblem.notConnected) { try await handler.offer(within: .seconds(10)) }
  }

  @Test func cancellingEndsTheWait() async throws {
    let handler = await handler(sent: Sent())
    let task = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("waits") { await handler.waiting == 1 }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await handler.waiting == 0)
  }

  /// The phone sends it each time it connects.
  @Test func serverRunningFalseStops() async throws {
    let stops = Mutex(0), handler = await handler(sent: Sent()) { stops.withLock { $0 += 1 } }
    let offer = Task { try await handler.offer(within: .seconds(10)) }
    try await eventually("waits") { await handler.waiting == 1 }
    await handler.receive(Packet(type: "kdeconnect.sftp", body: ["serverRunning": .bool(false)]))
    #expect(stops.withLock { $0 } == 1)
    #expect(await handler.waiting == 1)
    await handler.receive(Self.packet())
    #expect(try await offer.value.port == 1740)
  }

  @Test func theSwitchIsOffUntilTheUserTurnsItOn() throws {
    #expect(!DeviceSettings().showsFiles)
    #expect(try !JSONDecoder().decode(DeviceSettings.self, from: Data("{}".utf8)).showsFiles)
    var on = DeviceSettings()
    on.showsFiles = true
    #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(on)).showsFiles)
  }
}
