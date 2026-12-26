import Foundation
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

// One after another, like the payload tests.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TransferTests {
  private final class Shared: ShareReceiver {
    let items = Mutex<[String]>([])
    func text(_ text: String, from device: String) async { items.withLock { $0.append("text \(text.prefix(20))") } }
    func link(_ link: String, from device: String) async { items.withLock { $0.append("link \(link.prefix(20))") } }
  }
  private final class Box<Value: Sendable>: Sendable {
    private let state: Mutex<Value>
    init(_ value: Value) { state = Mutex(value) }
    var value: Value { get { state.withLock { $0 } } set { state.withLock { $0 = newValue } } }
  }

  private let root = FileManager.default.temporaryDirectory.appending(path: "idk-transfers-\(UUID().uuidString)")
  private var downloads: URL { root.appending(path: "Downloads") }
  private let space = Box<Int64>(1_000_000_000)
  private let shared = Shared()
  private let phone: SimulatedPhone
  private let id: String
  private let harness: Harness
  private let transfers: Transfers
  private let history = Box<[[Transfer]]>([])
  private let finished = Box<[Transfer]>([])

  init() async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    phone = try SimulatedPhone()
    id = await phone.identity.id
    let made = Box<Transfers?>(nil)
    harness = try await Harness(paired: [trusted(await phone.identity)], realTime: true, handlers: { [shared] context in
      context.settings.files ? [ShareHandler(deviceID: context.id, transfers: made.value!, receiver: shared)] : [ShareSendingHandler(deviceID: context.id, transfers: made.value!)]
    })
    var timing = TransferTiming()
    (timing.wait, timing.pause, timing.quiet, timing.missing) = (.seconds(2), .milliseconds(600), .milliseconds(300), .milliseconds(600))
    let first = Int.random(in: 20_000...50_000)
    let manager = harness.manager
    transfers = Transfers(
      identity: harness.mac, inbox: FileInbox(incoming: root.appending(path: "Incoming"), downloads: root.appending(path: "Downloads"), freeSpace: { [space] _ in space.value }),
      ports: first...(first + 25), host: "127.0.0.1", timing: timing, log: harness.log, connection: { manager }, onFinish: { [finished] in finished.value += [$0] })
    made.value = transfers
    Task { [transfers, history] in for await update in transfers.updates { history.value.append(update) } }
    await manager.start()
    try await eventually("listening") { [harness] in await harness.discovery.tcpPort != nil }
    try await connect()
  }

  private func connect() async throws {
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
  }

  private func stop() async {
    await transfers.stop(id)
    await harness.manager.stop()
    await phone.stop()
    try? FileManager.default.removeItem(at: root)
  }

  private var current: [Transfer] { history.value.last ?? [] }
  private func waitFor(_ state: TransferState, _ number: Int = 0) async throws {
    do { try await eventually("\(state)") { current.count > number && current[number].state == state } } catch {
      Issue.record("\(current.map { ($0.name, $0.state, $0.bytes) })")
      throw error
    }
  }

  private func file(_ name: String, _ count: Int) throws -> URL {
    let url = root.appending(path: name)
    try Data((0..<min(count, 65_536)).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: url)
    if count > 65_536 { try handle(url).truncate(atOffset: UInt64(count)) }
    return url
  }
  private func handle(_ url: URL) throws -> FileHandle { try FileHandle(forWritingTo: url) }

  private func offered() async throws -> Packet { try await phone.received("kdeconnect.share.request") }

  private func share(_ name: String, _ content: [UInt8], _ more: [String: JSONValue] = [:], fault: PayloadFault? = nil, pace: Duration? = nil) async throws {
    let packet = Packet(type: "kdeconnect.share.request", body: ["filename": .string(name)].merging(more) { $1 })
    if content.isEmpty { try await phone.send(packet) } else { try await phone.send(packet, payload: content, fault: fault, pace: pace) }
  }
  private func names(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? []).sorted() }

  // MARK: Sending

  /// It has nothing to do with the user's files, so it isn't listed.
  @Test func sendsDataThatIsNoFile() async throws {
    let cover = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0) })
    async let sending: Void = transfers.send(cover, with: Packet(type: "kdeconnect.mpris", body: ["player": .string("Mac")]), to: id)
    let packet = try await phone.received("kdeconnect.mpris")
    #expect(packet.payloadSize == 600_000 && packet.string("player") == "Mac")
    let fetched = try await phone.fetch(packet)
    try await sending
    #expect(Data(fetched) == cover && history.value.allSatisfy(\.isEmpty))
    await phone.disconnect()
    try await eventually("disconnected") { await harness.manager.transferPeer(id) == nil }
    await #expect(throws: TransferError.notConnected) { try await transfers.send(cover, with: packet, to: id) }
    await stop()
  }

  @Test func sendsABatch() async throws {
    let files = [try file("a.txt", 100_000), try file("b.txt", 0), try file("ü 🎄.txt", 3_000_000)]
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.25)], ofItemAtPath: files[0].path)
    try await transfers.send(files, to: id)
    var ended = ContinuousClock.now
    for (index, file) in files.enumerated() {
      let packet = try await offered()
      if index > 0 { #expect(ContinuousClock.now - ended < .milliseconds(400)) }
      #expect(packet.string("filename") == file.lastPathComponent && packet.int("numberOfFiles") == 3 && packet.int("totalPayloadSize") == 3_100_000)
      if index == 0 { #expect(packet.int("lastModified") == 1_700_000_000_250) }
      if index == 1 {
        #expect(packet.payloadSize == nil && packet.payloadPort == nil)
      } else {
        #expect(try await phone.fetch(packet) == Array(try Data(contentsOf: file)))
      }
      ended = .now
    }
    try await waitFor(.done)
    #expect(current.first?.finished == 3 && current.first?.fraction == 1)
    try await eventually("reported") { finished.value.map(\.state) == [.done] }
    let log = await harness.log.text()
    #expect(!log.contains("a.txt") && !log.contains("100000") && !log.contains("3000000") && !log.contains("3100000"))
    await stop()
  }

  @Test func checksBeforeSending() async throws {
    let good = try file("a.txt", 10)
    func expect(_ error: TransferError, _ name: String, _ make: (String) throws -> Void) async throws {
      let url = root.appending(path: name)
      try make(url.path)
      await #expect(throws: error) { try await transfers.send([good, url], to: id) }
    }
    try await expect(.isFolder, "folder") { try FileManager.default.createDirectory(atPath: $0, withIntermediateDirectories: false) }
    try await expect(.isFolder, "Some.app") { try FileManager.default.createDirectory(atPath: $0, withIntermediateDirectories: false) }
    try await expect(.cannotRead, "missing") { _ in }
    try await expect(.cannotRead, "pipe") { mkfifo($0, 0o600) }
    try await expect(.cannotRead, "secret") { FileManager.default.createFile(atPath: $0, contents: Data(), attributes: [.posixPermissions: 0]) }
    await #expect(throws: TransferError.notConnected) { try await transfers.send([good], to: "stranger") }
    #expect(current.isEmpty)
    // A link sends what it points to.
    let link = root.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
    try await transfers.send([link], to: id)
    let packet = try await offered()
    #expect(packet.string("filename") == "link.txt")
    #expect(try await phone.fetch(packet).count == 10)
    await stop()
  }

  @Test(arguments: ["shrinks", "grows", "is edited"]) func changedWhileSending(how: String) async throws {
    let url = try file("a.bin", 60_000_000)
    try await transfers.send([url], to: id)
    let packet = try await offered()
    // It is open now, and the phone hasn't come yet.
    switch how {
    case "shrinks": try handle(url).truncate(atOffset: 1_000_000)
    case "grows": try handle(url).truncate(atOffset: 60_000_001)
    default:
      let file = try handle(url)
      try file.write(contentsOf: Data([9]))
      try file.synchronize()
    }
    #expect(((try? await phone.fetch(packet)) ?? []).count < 60_000_000, "the phone must not take it for complete")
    try await waitFor(.failed(.changed))
    await stop()
  }

  @Test func changedFilesCanBeTriedAgain() async throws {
    let url = try file("a.bin", 3_000_000)
    try await transfers.send([url], to: id)
    let packet = try await offered()
    try handle(url).truncate(atOffset: 2_000_000)
    _ = try? await phone.fetch(packet)
    try await waitFor(.failed(.changed))
    await transfers.retry(current[0].id)
    #expect(try await phone.fetch(offered()).count == 2_000_000)
    try await waitFor(.done)
    #expect(current[0].total == 2_000_000)
    await stop()
  }

  @Test func deletedFilesCanNotBeTriedAgain() async throws {
    let url = try file("a.bin", 3_000_000)
    try await transfers.send([url], to: id)
    _ = try? await phone.fetch(offered(), fault: .otherCertificate)
    try await waitFor(.failed(.notFetched))
    try FileManager.default.removeItem(at: url)
    await transfers.retry(current[0].id)
    try await waitFor(.failed(.cannotRead))
    await stop()
  }

  /// Added up, they are more than a number can hold.
  @Test func absurdSizes() async throws {
    for name in ["a", "b", "c"] {
      var packet = Packet(type: "kdeconnect.share.request", body: ["filename": .string(name)])
      (packet.payloadSize, packet.payloadPort) = (.max, 1)
      await transfers.receive(packet, from: id)
    }
    try await eventually("failed") { current.contains { $0.state.isOver } }
    await stop()
  }

  @Test func retrySendsTheRest() async throws {
    let files = try ["a", "b", "c"].map { try file($0, 2_000_000) }
    try await transfers.send(files, to: id)
    _ = try await phone.fetch(offered())
    _ = try? await phone.fetch(offered(), fault: .otherCertificate)
    try await waitFor(.failed(.notFetched))
    #expect(current.first?.finished == 1)
    await transfers.retry(current[0].id)
    for name in ["b", "c"] {
      let packet = try await offered()
      #expect(packet.string("filename") == name && packet.int("numberOfFiles") == 2 && packet.int("totalPayloadSize") == 4_000_000)
      #expect(try await phone.fetch(packet).count == 2_000_000)
    }
    try await waitFor(.done)
    #expect(current.count == 1)
    await stop()
  }

  @Test func twoActionsInARow() async throws {
    let (a, b, c) = (try file("a", 1000), try file("b", 1000), try file("c", 1000))
    for file in [a, b, c] { try await transfers.send([file], to: id) }
    let first = try await offered()
    try await eventually("queued") { current.map(\.state) == [.running, .waiting, .waiting] }
    await transfers.cancel(current[1].id)
    _ = try await phone.fetch(first)
    let next = try await offered()
    #expect(next.string("filename") == "c")
    _ = try await phone.fetch(next)
    try await waitFor(.done, 2)
    #expect(current.map(\.state) == [.done, .cancelled, .done])
    await transfers.remove(current[0].id)
    try await eventually("removed") { current.count == 2 }
    await stop()
  }

  @Test(arguments: [(FetchFault.never, TransferError.notFetched), (.stopReading, .connectionLost), (.stopHalfway, .stoppedByPhone)])
  func sendingFailsHonestly(fault: FetchFault, error: TransferError) async throws {
    try await transfers.send([try file("a", 30_000_000)], to: id)
    _ = try await phone.fetch(offered(), fault: fault)
    try await waitFor(.failed(error))
    await stop()
  }

  @Test func cancelsSending() async throws {
    try await transfers.send([try file("a", 30_000_000), try file("b", 10)], to: id)
    _ = try await phone.fetch(offered(), fault: .stopReading)
    await transfers.cancel(try #require(current.first).id)
    try await waitFor(.cancelled)
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.share.request", within: .milliseconds(300)) }
    await stop()
  }

  // MARK: Receiving

  @Test(arguments: [true, false]) func receivesABatch(saysHowMany: Bool) async throws {
    let more: [String: JSONValue] = saysHowMany ? ["numberOfFiles": .int(3), "totalPayloadSize": .int(300_000), "lastModified": .int(1_700_000_000_000)] : [:]
    let content = [UInt8](repeating: 5, count: 150_000)
    try await share("a.txt", content, more)
    try await share("empty.txt", [], more)
    try await share("a.txt", content, more)
    try await waitFor(.done)
    #expect(current.count == 1 && current[0].finished == 3 && current[0].files == 3 && current[0].saved.count == 3)
    #expect(names("Downloads") == ["a 2.txt", "a.txt", "empty.txt"] && names("Incoming").isEmpty)
    #expect(try Data(contentsOf: downloads.appending(path: "a.txt")) == Data(content))
    #expect(finished.value.count == 1)
    await stop()
  }

  /// The second file begins at 0 again, while the whole goes on from the half.
  @Test(arguments: [true, false]) func eachFileHasItsOwnProgress(isSending: Bool) async throws {
    let content = [UInt8](repeating: 5, count: 65_536 * 40)
    if isSending {
      try await transfers.send([try file("a", content.count), try file("b", content.count)], to: id)
      _ = try await phone.fetch(offered())
      let second = try await offered()
      try await eventually("the second waits") { current.first?.name == "b" && current.first?.fileFraction == 0 && current.first?.fraction == 0.5 }
      _ = try await phone.fetch(second)
    } else {
      let more: [String: JSONValue] = ["numberOfFiles": .int(2), "totalPayloadSize": .int(Int64(2 * content.count))]
      try await share("a", content, more)
      try await eventually("the first") { current.first?.finished == 1 }
      #expect(current.first?.fileFraction == 1 && current.first?.fraction == 0.5)
      try await share("b", content, more, pace: .milliseconds(10))
    }
    try await waitFor(.done)
    let second = history.value.compactMap(\.first).filter { $0.name == "b" && $0.state == .running && $0.finished == 1 }
    #expect(isSending || !second.isEmpty)
    #expect(second.allSatisfy { abs(($0.fileFraction ?? -1) - (2 * ($0.fraction ?? -1) - 1)) < 0.001 })
    await stop()
  }

  @Test func updatesTheTotal() async throws {
    try await share("a", [1, 2, 3], ["numberOfFiles": .int(1), "totalPayloadSize": .int(3)], fault: .stall)
    try await eventually("running") { current.first?.state == .running }
    try await phone.send(Packet(type: "kdeconnect.share.request.update", body: ["numberOfFiles": .int(4), "totalPayloadSize": .int(99)]))
    try await eventually("updated") { current.first?.files == 4 && current.first?.total == 99 }
    await stop()
  }

  @Test func fetchesAtOnce() async throws {
    for name in ["a", "b", "c", "d"] { try await share(name, [1, 2, 3], ["numberOfFiles": .int(4)], fault: .stall) }
    try await eventually("all fetched", within: .milliseconds(400)) { phone.payloadConnections.opened == 4 }
    await stop()
  }

  @Test(arguments: [(PayloadFault.stall, TransferError.connectionLost), (.cutShort, .stoppedByPhone), (.tooLong, .stoppedByPhone), (.breakOff, .stoppedByPhone)])
  func receivingFailsHonestly(fault: PayloadFault, error: TransferError) async throws {
    try await share("a", [UInt8](repeating: 1, count: 300_000), fault: fault)
    try await waitFor(.failed(error))
    #expect(names("Downloads").isEmpty && names("Incoming").isEmpty)
    await stop()
  }

  @Test func unknownSize() async throws {
    var packet = Packet(type: "kdeconnect.share.request", body: ["filename": .string("a")])
    packet.payloadSize = -1
    try await phone.send(packet, payload: [1, 2, 3], keepsSize: true)
    try await waitFor(.done)
    #expect(current[0].fraction == nil && names("Downloads") == ["a"])
    await stop()
  }

  @Test func fullDisk() async throws {
    space.value = 100_000_100
    let more: [String: JSONValue] = ["numberOfFiles": .int(2), "totalPayloadSize": .int(400)]
    try await share("a", [UInt8](repeating: 1, count: 200), more)
    try await waitFor(.failed(.diskFull))
    try await eventually("the phone isn't kept waiting") { phone.payloadConnections.ended == 1 }
    try await share("b", [UInt8](repeating: 1, count: 200), more)
    try await eventually("nor for the next one") { phone.payloadConnections.ended == 2 }
    try await Task.sleep(for: .milliseconds(150))
    #expect(current.count == 1)
    await stop()
  }

  @Test func fewerThanAnnounced() async throws {
    try await share("a", [1], ["numberOfFiles": .int(3)])
    try await waitFor(.failed(.notAll))
    #expect(current[0].finished == 1 && names("Downloads") == ["a"])
    await stop()
  }

  @Test func cancelsReceiving() async throws {
    let more: [String: JSONValue] = ["numberOfFiles": .int(2), "totalPayloadSize": .int(6)]
    try await share("a", [1, 2, 3], more, fault: .stall)
    try await eventually("running") { phone.payloadConnections.opened == 1 && !current.isEmpty }
    await transfers.cancel(current[0].id)
    try await share("b", [1, 2, 3], more)
    try await eventually("both released") { phone.payloadConnections.ended == 2 }
    try await Task.sleep(for: .milliseconds(150))
    #expect(current.map(\.state) == [.cancelled] && names("Downloads").isEmpty && names("Incoming").isEmpty)
    await stop()
  }

  @Test func survivesReconnecting() async throws {
    try await share("a", [UInt8](repeating: 1, count: 65_536 * 10), pace: .milliseconds(60))
    try await eventually("begun") { (current.first?.bytes ?? 0) > 0 }
    await phone.disconnect()
    try await harness.waitFor("gone", id) { $0.connection != .connected }
    try await connect()
    try await waitFor(.done)
    await stop()
  }

  @Test(arguments: [true, false]) func unwantedOnesStop(unpairs: Bool) async throws {
    try await share("a", [UInt8](repeating: 1, count: 65_536 * 10), pace: .milliseconds(60))
    try await transfers.send([try file("b", 30_000_000)], to: id)
    _ = try await phone.fetch(offered(), fault: .stopReading)
    try await eventually("both running") { current.count == 2 && current.allSatisfy { $0.state == .running && $0.bytes > 0 } }
    if unpairs { await harness.manager.unpair(id) } else { await harness.manager.changeSettings(for: id) { $0.files = false } }
    try await eventually("stopped") { current.first?.state == .cancelled && (current.last?.state == .cancelled) == unpairs }
    try await Task.sleep(for: .milliseconds(100))
    #expect(names("Downloads").isEmpty && names("Incoming").isEmpty)
    await stop()
  }

  @Test func strangersCanNotShare() async throws {
    let stranger = try SimulatedPhone(name: "Stranger")
    try await stranger.connect(toPort: harness.port(), targetID: harness.mac.id)
    let packet = Packet(type: "kdeconnect.share.request", body: ["filename": .string("a")])
    try await stranger.send(packet, payload: [1, 2, 3])
    try await stranger.send(Packet(type: "kdeconnect.share.request", body: ["url": .string("https://example.com")]))
    try await stranger.send(Packet(type: "kdeconnect.share.request", body: ["text": .string("a")]))
    // Also not if it gets past the manager.
    await transfers.receive(packet, from: await stranger.identity.id)
    try await Task.sleep(for: .milliseconds(200))
    #expect(stranger.payloadConnections.opened == 0 && shared.items.withLock { $0.isEmpty } && names("Downloads").isEmpty)
    await stranger.stop()
    await stop()
  }

  @Test func progressIsThrottled() async throws {
    try await share("a", [UInt8](repeating: 1, count: 65_536 * 60), pace: .milliseconds(10))
    try await waitFor(.done)
    let running = history.value.filter { $0.first?.state == .running }
    #expect((3...16).contains(running.count), "\(running.count)")
    #expect(current[0].bytes == 65_536 * 60)
    await stop()
  }

  @Test func sharedTextAndLinks() async throws {
    func share(_ key: String, _ text: String) async throws { try await phone.send(Packet(type: "kdeconnect.share.request", body: [key: .string(text)])) }
    try await share("text", String(repeating: "a", count: 1_048_577))
    try await share("url", "https://" + String(repeating: "a", count: 8_185))
    try await share("text", "")
    try await share("text", "Hello")
    try await share("url", "https://example.com")
    try await eventually("arrived") { shared.items.withLock { $0 } == ["text Hello", "link https://example.com"] }

    try await harness.manager.sendLink(URL(string: "https://example.com/a?b=c")!, to: id)
    #expect(try await offered().body == ["url": .string("https://example.com/a?b=c")])
    try await harness.manager.sendText("Hi", to: id)
    #expect(try await offered().body == ["text": .string("Hi")])
    await #expect(throws: ManagerError.notConnected) { try await harness.manager.sendText("Hi", to: "stranger") }
    await stop()
  }
}
