import Crypto
import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

/// macOS's own SFTP server, in a folder of its own.
final class LocalFolder: Sendable {
  let url: URL
  init() throws {
    url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "idkconnect-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: url) }

  func path(_ name: String = "") -> [UInt8] { Array((url.path + (name.isEmpty ? "" : "/" + name)).utf8) }
  func write(_ name: String, _ data: Data) throws { try data.write(to: url.appending(path: name)) }
  func server(writable: Bool = false) throws -> ProcessChannel { try ProcessChannel("/usr/libexec/sftp-server", writable ? [] : ["-R"]) }
  func read(_ name: String) throws -> Data { try Data(contentsOf: url.appending(path: name)) }
  var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
  func client(writable: Bool = false) async throws -> SFTPClient {
    let client = SFTPClient(channel: try server(writable: writable), clock: ContinuousClock())
    try await client.start()
    return client
  }
}

/// A server played by the test: it answers only when told to.
final class FakeChannel: ByteChannel {
  let incoming: AsyncThrowingStream<[UInt8], any Error>
  private let continuation: AsyncThrowingStream<[UInt8], any Error>.Continuation
  let sent = Mutex<[[UInt8]]>([]), isClosed = Mutex(false)
  init() { (incoming, continuation) = AsyncThrowingStream.makeStream() }

  func write(_ bytes: [UInt8]) async throws { sent.withLock { $0.append(bytes) } }
  func close() async {
    isClosed.withLock { $0 = true }
    continuation.finish()
  }
  func end(_ error: (any Error)? = nil) { continuation.finish(throwing: error) }

  /// `type` and what follows the length and the type.
  func answer(_ type: UInt8, _ body: [UInt8]) { continuation.yield(UInt32(body.count + 1).bytes + [type] + body) }
  func answerData(_ request: [UInt8], _ data: [UInt8]) { answer(103, Array(request[5..<9]) + UInt32(data.count).bytes + data) }
  func answerHandle(_ request: [UInt8]) { answer(102, Array(request[5..<9]) + [0, 0, 0, 1, 7]) }
  func answerStatus(_ request: [UInt8], _ code: UInt8) { answer(101, Array(request[5..<9]) + [0, 0, 0, code]) }
  func requests(_ type: UInt8) -> [[UInt8]] { sent.withLock { $0.filter { $0[4] == type } } }

  func started(_ clock: any Clock<Duration> = ManualClock()) async throws -> SFTPClient {
    let client = SFTPClient(channel: self, clock: clock)
    answer(2, [0, 0, 0, 3])
    try await client.start()
    return client
  }
}
extension UInt32 { var bytes: [UInt8] { withUnsafeBytes(of: bigEndian) { Array($0) } } }

@Suite(.timeLimit(.minutes(1)))
struct SFTPClientTests {
  private func contents(_ client: SFTPClient, _ path: [UInt8]) async throws -> [UInt8] {
    let all = Mutex<[UInt8]>([])
    let size = try await client.read(path) { bytes in all.withLock { $0 += bytes } }
    let read = all.withLock { $0 }
    #expect(size == read.count)
    return read
  }
  private func names(_ client: SFTPClient, _ path: [UInt8]) async throws -> (files: [RemoteFile], pages: Int) {
    let all = Mutex<([RemoteFile], Int)>(([], 0))
    try await client.list(path) { page in all.withLock { $0.0 += page; $0.1 += 1 } }
    let (files, pages) = all.withLock { $0 }
    return (files, pages)
  }

  /// Gives the contents in pieces.
  private func pieces(_ data: [UInt8]) -> @Sendable () throws -> [UInt8] {
    let left = Mutex(data[...])
    return { left.withLock { left in
      defer { left = left.dropFirst(32_768) }
      return Array(left.prefix(32_768))
    } }
  }

  // MARK: Changing something, against macOS's server

  @Test(arguments: [0, 1, 32_768, 32_769, 5_000_000]) func writesAFile(_ size: Int) async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true), data = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7) }, sent = Mutex<[Int64]>([])
    #expect(await client.canReplace)
    #expect(try await client.write(folder.path("a"), from: pieces(data), progress: { count in sent.withLock { $0.append(count) } }) == size)
    #expect(try Array(folder.read("a")) == data)
    #expect(sent.withLock { $0 } == sent.withLock { $0 }.sorted() && sent.withLock { $0.last ?? 0 } == size)
    await client.close()
  }

  @Test func neverWritesOverAFile() async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true)
    try folder.write("a", Data([1]))
    await #expect(throws: SFTPError.failed(4)) { try await client.write(folder.path("a"), from: pieces([2, 3]), progress: { _ in }) }
    #expect(try folder.read("a") == Data([1]))
    await client.close()
  }

  @Test func aPlainRenameNeverReplaces() async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true)
    try folder.write("a", Data([1]))
    try folder.write("b", Data([2]))
    await #expect(throws: SFTPError.failed(4)) { try await client.rename(folder.path("a"), to: folder.path("b")) }
    #expect(try folder.read("a") == Data([1]) && folder.read("b") == Data([2]))
    try await client.rename(folder.path("a"), to: folder.path("c"))
    #expect(folder.names == ["b", "c"])
    await client.close()
  }

  @Test func replacesInOneStep() async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true)
    try folder.write("old", Data([1]))
    try folder.write("new", Data([2]))
    try await client.replace(folder.path("old"), with: folder.path("new"))
    #expect(try folder.names == ["old"] && folder.read("old") == Data([2]))
    await client.close()
  }

  @Test func foldersAndDeleting() async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true)
    try await client.makeFolder(folder.path("d"))
    try folder.write("d/a", Data())
    await #expect(throws: SFTPError.failed(4)) { try await client.removeFolder(folder.path("d")) }
    #expect(folder.names == ["d"])
    try await client.remove(folder.path("d/a"))
    await #expect(throws: SFTPError.noSuchFile) { try await client.remove(folder.path("d/a")) }
    try await client.removeFolder(folder.path("d"))
    #expect(folder.names.isEmpty)
    await client.close()
  }

  @Test func setsTheTime() async throws {
    let folder = try LocalFolder(), client = try await folder.client(writable: true)
    try folder.write("a", Data([1]))
    try await client.setTime(of: folder.path("a"), to: 1_700_000_000)
    #expect(try await client.status(of: folder.path("a")).modified == 1_700_000_000)
    await client.close()
  }

  // MARK: Changing something, against a server played by the test

  private func writing(_ channel: FakeChannel, _ client: SFTPClient, _ count: Int) async throws -> Task<UInt64, any Error> {
    let task = Task { try await client.write([0x2F], from: pieces([UInt8](repeating: 1, count: count)), progress: { _ in }) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    return task
  }

  @Test func aWriteThatFailsStopsTheRest() async throws {
    let channel = FakeChannel(), client = try await channel.started(), task = try await writing(channel, client, 32_768 * 100)
    try await eventually("sent ahead") { channel.requests(6).count == 8 }
    for index in 0..<2 { channel.answerStatus(channel.requests(6)[index], 0) }
    channel.answerStatus(channel.requests(6)[2], 4)
    await #expect(throws: SFTPError.failed(4)) { try await task.value }
    try await eventually("closed") { channel.requests(4).count == 1 }
    #expect(channel.requests(6).count <= 12)
    await client.close()
  }

  @Test func anErrorOnClosingCounts() async throws {
    let channel = FakeChannel(), client = try await channel.started(), task = try await writing(channel, client, 5)
    try await eventually("sent") { channel.requests(6).count == 1 }
    channel.answerStatus(channel.requests(6)[0], 0)
    try await eventually("closed") { channel.requests(4).count == 1 }
    #expect(channel.requests(200).isEmpty) // It didn't say that it can.
    channel.answerStatus(channel.requests(4)[0], 4)
    await #expect(throws: SFTPError.failed(4)) { try await task.value }
    await client.close()
  }

  @Test func cancellingAWriteClosesTheFile() async throws {
    let channel = FakeChannel(), client = try await channel.started(), task = try await writing(channel, client, 32_768 * 100)
    try await eventually("sent ahead") { channel.requests(6).count == 8 }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    try await eventually("closed") { channel.requests(4).count == 1 }
    await client.close()
  }

  @Test func writesFurtherAheadWhileAnswersComeQuickly() async throws {
    let clock = ManualClock(), channel = FakeChannel(), client = try await channel.started(clock), task = try await writing(channel, client, 32_768 * 400)
    for index in 0..<200 {
      try await eventually("sent more") { channel.requests(6).count > index }
      clock.advance(by: .milliseconds(1))
      channel.answerStatus(channel.requests(6)[index], 0)
    }
    try await eventually("ahead") { channel.requests(6).count == 264 }
    task.cancel()
    _ = await task.result
    await client.close()
  }

  @Test func foldersDontWaitForUploads() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let files = (0..<6).map { _ in Task { try await client.write([0x2F], from: pieces([1]), progress: { _ in }) } }
    try await eventually("three at a time") { channel.requests(3).count == 3 }
    let folder = Task { try await names(client, [0x2F]) }
    try await eventually("the folder") { channel.requests(11).count == 1 }
    for task in files + [] { task.cancel() }
    folder.cancel()
    await client.close()
  }

  // MARK: Against macOS's server

  @Test func listsAFolderInPages() async throws {
    let folder = try LocalFolder()
    for number in 0..<3000 { try folder.write("file \(number)", Data()) }
    let client = try await folder.client()
    let (files, pages) = try await names(client, folder.path())
    #expect(Set(files.map(\.name)) == Set((0..<3000).map { Array("file \($0)".utf8) }) && files.count == 3000)
    #expect(pages > 5)
    await client.close()
  }

  @Test(arguments: [0, 1, 32768, 5_000_001]) func readsFiles(_ size: Int) async throws {
    let folder = try LocalFolder(), data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ $0 >> 8) })
    try folder.write("file", data)
    let client = try await folder.client()
    #expect(try await SHA256.hash(data: contents(client, folder.path("file"))) == SHA256.hash(data: data))
    let status = try await client.status(of: folder.path("file"))
    #expect(status.kind == .file && status.size == size)
    #expect(abs(Double(status.modified) - Date().timeIntervalSince1970) < 60)
    await client.close()
  }

  @Test func saysWhyAFileCantBeRead() async throws {
    let folder = try LocalFolder()
    try folder.write("secret", Data([1]))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.url.appending(path: "secret").path)
    let client = try await folder.client()
    await #expect(throws: SFTPError.noSuchFile) { try await contents(client, folder.path("missing")) }
    await #expect(throws: SFTPError.noSuchFile) { try await names(client, folder.path("missing")) }
    await #expect(throws: SFTPError.noSuchFile) { try await client.status(of: folder.path("missing")) }
    await #expect(throws: SFTPError.noPermission) { try await contents(client, folder.path("secret")) }
    // It goes on after errors.
    #expect(try await names(client, folder.path()).files.count == 1)
    await client.close()
  }

  @Test func tellsKindsApart() async throws {
    let folder = try LocalFolder()
    try folder.write("file", Data())
    try FileManager.default.createDirectory(at: folder.url.appending(path: "folder"), withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(atPath: folder.url.appending(path: "link").path, withDestinationPath: "file")
    let client = try await folder.client()
    let kinds = try await names(client, folder.path()).files.map { (String(decoding: $0.name, as: UTF8.self), $0.kind) }.sorted { $0.0 < $1.0 }
    #expect(kinds.map(\.0) == ["file", "folder", "link"] && kinds.map(\.1) == [.file, .folder, .other])
    #expect(try await client.status(of: folder.path("link")).kind == .other)
    await client.close()
  }

  @Test func endingItEndsTheProgram() async throws {
    let folder = try LocalFolder(), channel = try folder.server(), client = SFTPClient(channel: channel, clock: ContinuousClock())
    try await client.start()
    #expect(channel.isRunning)
    await client.close()
    try await eventually("ended") { !channel.isRunning }
    await #expect(throws: FilesProblem.lost) { try await client.status(of: folder.path()) }
  }

  // MARK: Against one played by the test

  /// The Mac's own disk doesn't keep both spellings, a phone does.
  @Test func namesStayAsTheyAre() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await names(client, [0x2F]) }
    try await eventually("opened") { channel.requests(11).count == 1 }
    channel.answerHandle(channel.requests(11)[0])
    // Several at once, because each answer has only some of the files.
    try await eventually("asked") { channel.requests(12).count == 4 }
    let spellings = [Array("e\u{301}".utf8), Array("\u{E9}".utf8), [0xFF, 0xFE]]
    var body = Array(channel.requests(12)[0][5..<9]) + UInt32(3).bytes
    for name in spellings { body += UInt32(name.count).bytes + name + UInt32(0).bytes + [0, 0, 0, 4, 0, 0, 0x81, 0xA4] }
    channel.answer(104, body)
    try await eventually("asked on") { channel.requests(12).count == 5 }
    for request in channel.requests(12)[1...] { channel.answerStatus(request, 1) }
    try await eventually("closed") { channel.requests(4).count == 1 }
    channel.answerStatus(channel.requests(4)[0], 0)
    #expect(try await task.value.files.map(\.name) == spellings)
  }

  /// How many pieces it asks for ahead, after so many answers that each take this long.
  @Test(arguments: [(200, Duration.milliseconds(1), 64), (60, .seconds(1), 8)])
  func asksFurtherAheadWhileAnswersComeQuickly(_ answers: Int, _ delay: Duration, _ expected: Int) async throws {
    let clock = ManualClock(), channel = FakeChannel(), client = try await channel.started(clock)
    let task = Task { try await client.read([0x2F]) { _ in } }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("asked ahead") { channel.requests(5).count == 8 }
    for index in 0..<answers {
      try await eventually("asked for more") { channel.requests(5).count > index }
      clock.advance(by: delay)
      channel.answerData(channel.requests(5)[index], [UInt8](repeating: 1, count: 32_768))
      try await eventually("goes on") { channel.requests(5).count > index + 8 }
    }
    try await eventually("ahead") { channel.requests(5).count == answers + expected }
    task.cancel()
    _ = await task.result
    await client.close()
  }

  @Test func onlyVersion3() async throws {
    let channel = FakeChannel(), client = SFTPClient(channel: channel, clock: ManualClock())
    channel.answer(2, [0, 0, 0, 2])
    await #expect(throws: FilesProblem.badOffer) { try await client.start() }
    #expect(channel.isClosed.withLock { $0 })
  }

  @Test func answersInAnyOrder() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await contents(client, [0x2F]) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("asked ahead") { channel.requests(5).count == 8 }
    let reads = channel.requests(5)
    for index in reads.indices.reversed() {
      if index < 3 { channel.answerData(reads[index], [UInt8](repeating: UInt8(index), count: 32768)) } else { channel.answerStatus(reads[index], 1) }
    }
    try await eventually("closed") { channel.requests(4).count == 1 }
    channel.answerStatus(channel.requests(4)[0], 0)
    let read = try await task.value
    #expect(read.count == 3 * 32768 && read[0] == 0 && read[32768] == 1 && read[65536] == 2)
  }

  /// Servers may send less than was asked for. That isn't the end.
  @Test func aShortAnswerIsntTheEnd() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await contents(client, [0x2F]) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("asked ahead") { channel.requests(5).count == 8 }
    let reads = channel.requests(5)
    channel.answerData(reads[0], [1, 2, 3])
    channel.answerData(reads[1], [9])
    for read in reads[2...] { channel.answerStatus(read, 1) }
    // Only the rest of the first piece is missing: 32765 bytes from the third on.
    try await eventually("asked for the rest") { channel.requests(5).count == 9 }
    let rest = channel.requests(5)[8]
    #expect(Array(rest[14..<26]) == [0, 0, 0, 0, 0, 0, 0, 3] + UInt32(32765).bytes)
    channel.answerData(rest, [UInt8](repeating: 4, count: 32765))
    try await eventually("asked for the rest of the second") { channel.requests(5).count == 11 } // and one piece further ahead
    #expect(Array(channel.requests(5)[10][14..<26]) == [0, 0, 0, 0, 0, 0, 0x80, 1] + UInt32(32767).bytes)
    channel.answerStatus(channel.requests(5)[10], 1)
    try await eventually("closed") { channel.requests(4).count == 1 }
    channel.answerStatus(channel.requests(4)[0], 0)
    let read = try await task.value
    #expect(read.count == 32769 && Array(read[0..<4]) == [1, 2, 3, 4] && read.last == 9)
  }

  @Test func aFolderDoesntWaitForFiles() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let files = (0..<6).map { _ in Task { try await contents(client, [0x2F]) } }
    try await eventually("three files at a time") { channel.requests(3).count == 3 }
    let folder = Task { try await names(client, [0x2F]) }
    try await eventually("the folder too") { channel.requests(11).count == 1 }
    #expect(channel.requests(3).count == 3)
    channel.answerStatus(channel.requests(11)[0], 2)
    await #expect(throws: SFTPError.noSuchFile) { try await folder.value }
    // One that is over makes room for the next.
    channel.answerStatus(channel.requests(3)[0], 2)
    try await eventually("the fourth") { channel.requests(3).count == 4 }
    await client.close()
    for file in files { _ = await file.result }
  }

  @Test func anAnswerNobodyAskedForEndsIt() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await client.status(of: [0x2F]) }
    try await eventually("asked") { channel.requests(7).count == 1 }
    channel.answer(101, [9, 9, 9, 9, 0, 0, 0, 0])
    await #expect(throws: SFTPError.nonsense) { try await task.value }
    #expect(channel.isClosed.withLock { $0 })
  }

  @Test func silenceEndsIt() async throws {
    let clock = ManualClock(), channel = FakeChannel(), client = try await channel.started(clock)
    let first = Task { try await client.status(of: [0x2F]) }
    // Otherwise the second one can be asked before it.
    try await eventually("asked once") { channel.requests(7).count == 1 }
    try await clock.waitForSleeper(.seconds(15))
    clock.advance(by: .seconds(14))
    let second = Task { try await client.status(of: [0x2F]) }
    try await eventually("asked twice") { channel.requests(7).count == 2 }
    // Any sign of life counts.
    channel.answerStatus(channel.requests(7)[0], 2)
    await #expect(throws: SFTPError.noSuchFile) { try await first.value }
    clock.advance(by: .seconds(1))
    try await clock.waitForSleeper(.seconds(14))
    #expect(!channel.isClosed.withLock { $0 })
    clock.advance(by: .seconds(14))
    await #expect(throws: FilesProblem.timedOut) { try await second.value }
    #expect(channel.isClosed.withLock { $0 })
  }

  @Test func silenceWithoutQuestionsIsFine() async throws {
    let clock = ManualClock(), channel = FakeChannel(), client = try await channel.started(clock)
    clock.advance(by: .seconds(1000))
    let task = Task { try await client.status(of: [0x2F]) }
    try await eventually("asked") { channel.requests(7).count == 1 }
    channel.answerStatus(channel.requests(7)[0], 2)
    await #expect(throws: SFTPError.noSuchFile) { try await task.value }
  }

  @Test func theReasonForTheEndReachesEveryone() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await contents(client, [0x2F]) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("asked") { !channel.requests(5).isEmpty }
    channel.answerData(channel.requests(5)[0], [UInt8](repeating: 1, count: 32768))
    channel.end()
    await #expect(throws: FilesProblem.lost) { try await task.value }

    let refused = FakeChannel(), other = SFTPClient(channel: refused, clock: ManualClock())
    refused.end(FilesProblem.wrongKey)
    await #expect(throws: FilesProblem.wrongKey) { try await other.start() }
  }

  @Test func cancellingClosesTheFile() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await contents(client, [0x2F]) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("asked ahead") { channel.requests(5).count == 8 }
    task.cancel()
    try await eventually("closed") { channel.requests(4).count == 1 }
    channel.answerStatus(channel.requests(4)[0], 0)
    await #expect(throws: CancellationError.self) { try await task.value }
    // Late answers to what was asked before are no nonsense.
    for read in channel.requests(5) { channel.answerStatus(read, 1) }
    let next = Task { try await client.status(of: [0x2F]) }
    try await eventually("goes on") { channel.requests(7).count == 1 }
    channel.answerStatus(channel.requests(7)[0], 2)
    await #expect(throws: SFTPError.noSuchFile) { try await next.value }
  }

  @Test func aFileOpenedTooLateIsClosed() async throws {
    let channel = FakeChannel(), client = try await channel.started()
    let task = Task { try await contents(client, [0x2F]) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("closed") { channel.requests(4).count == 1 }
  }

  /// Slow storage can take long to take everything in. The whole file would be sent again otherwise.
  @Test func storingMayTakeLong() async throws {
    let clock = ManualClock(), channel = FakeChannel(), client = SFTPClient(channel: channel, clock: clock), name = Array("fsync@openssh.com".utf8)
    channel.answer(2, [0, 0, 0, 3] + UInt32(name.count).bytes + name + [0, 0, 0, 1, 0x31])
    try await client.start()
    let task = Task { try await client.write([0x2F], from: pieces([1]), progress: { _ in }) }
    try await eventually("opened") { channel.requests(3).count == 1 }
    channel.answerHandle(channel.requests(3)[0])
    try await eventually("sent") { channel.requests(6).count == 1 }
    channel.answerStatus(channel.requests(6)[0], 0)
    for type: UInt8 in [200, 4] {
      try await eventually("asked") { channel.requests(type).count == 1 }
      for _ in 0..<20 {
        clock.advance(by: .seconds(10))
        try await Task.sleep(for: .milliseconds(3))
      }
      #expect(await client.isOpen)
      channel.answerStatus(channel.requests(type)[0], 0)
    }
    #expect(try await task.value == 1)
    await client.close()
  }
}
