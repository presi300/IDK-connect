import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

struct DeviceFilesTests {
  /// A device whose channels answer the start by themselves, and every other question only when told to.
  private final class Device: Sendable {
    let channels = Mutex<[FakeChannel]>([]), offers = Mutex(0), refusal = Mutex<FilesProblem?>(nil)
    let clock = ManualClock()
    func files() -> DeviceFiles {
      DeviceFiles(offer: { [self] in
        offers.withLock { $0 += 1 }
        if let refusal = refusal.withLock({ $0 }) { throw refusal }
        return try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["port": .int(1740), "user": .string("u"), "password": .string("p"), "path": .string("/a")]))
      }, open: { [self] _ in
        let channel = FakeChannel()
        channel.answer(2, [0, 0, 0, 3])
        channels.withLock { $0.append(channel) }
        return channel
      }, clock: clock)
    }
    var count: Int { channels.withLock { $0.count } }
    func channel(_ index: Int) -> FakeChannel { channels.withLock { $0[index] } }
    /// Answers the question with this number that something isn't there.
    func answer(_ index: Int, question: Int = 0) async throws {
      try await eventually("asked") { self.count > index && self.channel(index).requests(7).count > question }
      channel(index).answerStatus(channel(index).requests(7)[question], 2)
    }
  }
  private func ask(_ files: DeviceFiles) -> Task<RemoteFile, any Error> { Task { try await files.use { try await $0.status(of: [0x2F]) } } }

  @Test func opensOnceForManyRequests() async throws {
    let device = Device(), files = device.files()
    let tasks = (0..<10).map { _ in ask(files) }
    for question in 0..<10 { try await device.answer(0, question: question) }
    for task in tasks { await #expect(throws: SFTPError.noSuchFile) { try await task.value } }
    #expect(device.count == 1 && device.offers.withLock { $0 } == 1)
    #expect(try await files.storages().map(\.path) == ["/a"])
    #expect(device.count == 1)
  }

  @Test func closesFiveMinutesAfterTheLastRequest() async throws {
    let device = Device(), files = device.files(), clock = device.clock
    for question in 0..<2 {
      let task = ask(files)
      try await device.answer(0, question: question)
      _ = await task.result
      try await clock.waitForSleeper(.seconds(300))
      clock.advance(by: .seconds(299))
    }
    #expect(!device.channel(0).isClosed.withLock { $0 })
    clock.advance(by: .seconds(1))
    try await eventually("closed") { device.channel(0).isClosed.withLock { $0 } }
    // The next one opens it again.
    let next = ask(files)
    try await device.answer(1)
    await #expect(throws: SFTPError.noSuchFile) { try await next.value }
  }

  @Test func askingForTheStoragesOpensItOnlyForAWhile() async throws {
    let device = Device(), files = device.files()
    _ = try await files.storages()
    try await device.clock.waitForSleeper(.seconds(300))
    device.clock.advance(by: .seconds(300))
    try await eventually("closed") { device.channel(0).isClosed.withLock { $0 } }
  }

  @Test func aLongRequestIsntIdle() async throws {
    let device = Device(), files = device.files()
    let long = Task { try await files.use { _ in try await device.clock.sleep(for: .seconds(1000)) } }
    try await device.clock.waitForSleeper(.seconds(1000))
    device.clock.advance(by: .seconds(999))
    try await Task.sleep(for: .milliseconds(20))
    #expect(!device.channel(0).isClosed.withLock { $0 })
    device.clock.advance(by: .seconds(1))
    try await long.value
  }

  /// The device has restarted its server, or we were asleep.
  @Test func aStaleConnectionIsReplaced() async throws {
    let device = Device(), files = device.files()
    let first = ask(files)
    try await device.answer(0)
    _ = await first.result
    let second = ask(files)
    try await eventually("asked") { device.channel(0).requests(7).count == 2 }
    device.channel(0).end()
    try await device.answer(1)
    await #expect(throws: SFTPError.noSuchFile) { try await second.value }
    #expect(device.offers.withLock { $0 } == 2)

    // Already gone before the question.
    device.channel(1).end()
    try await Task.sleep(for: .milliseconds(20))
    let third = ask(files)
    try await device.answer(2)
    await #expect(throws: SFTPError.noSuchFile) { try await third.value }
  }

  @Test func tellsWhenTheDeviceEndsIt() async throws {
    let device = Device(), files = device.files(), losses = Mutex(0)
    await files.setOnLost { losses.withLock { $0 += 1 } }
    _ = try await files.storages()
    await files.close()
    _ = try await files.storages()
    await files.serverStopped()
    _ = try await files.storages()
    #expect(losses.withLock { $0 } == 0)
    await device.channel(2).close()
    try await eventually("told") { losses.withLock { $0 } == 1 }
    try await Task.sleep(for: .milliseconds(20))
    #expect(losses.withLock { $0 } == 1)
  }

  @Test func onlyOneMoreTry() async throws {
    let device = Device(), files = device.files()
    let first = ask(files)
    try await device.answer(0)
    _ = await first.result
    let second = ask(files)
    try await eventually("asked") { device.channel(0).requests(7).count == 2 }
    device.channel(0).end()
    try await eventually("asked again") { device.count == 2 && device.channel(1).requests(7).count == 1 }
    device.channel(1).end()
    await #expect(throws: FilesProblem.lost) { try await second.value }
    #expect(device.count == 2)
  }

  @Test func aFreshConnectionThatFailsIsntRepeated() async throws {
    let device = Device(), files = device.files()
    let task = ask(files)
    try await eventually("asked") { device.count == 1 && device.channel(0).requests(7).count == 1 }
    device.channel(0).end()
    await #expect(throws: FilesProblem.lost) { try await task.value }
    #expect(device.count == 1)
  }

  @Test func closingEndsWhatWaits() async throws {
    let device = Device(), files = device.files()
    let task = ask(files)
    try await eventually("asked") { device.count == 1 && device.channel(0).requests(7).count == 1 }
    await files.close()
    await #expect(throws: FilesProblem.notConnected) { try await task.value }
    #expect(device.channel(0).isClosed.withLock { $0 } && device.count == 1)
  }

  @Test func closingWhileItOpens() async throws {
    let gate = AsyncStream<Void>.makeStream(), channel = FakeChannel()
    let files = DeviceFiles(offer: {
      for await _ in gate.stream { break }
      return try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["port": .int(1740), "user": .string("u"), "password": .string("p"), "path": .string("/a")]))
    }, open: { _ in
      channel.answer(2, [0, 0, 0, 3])
      return channel
    }, clock: ManualClock())
    let task = ask(files)
    try await eventually("opening") { await files.isOpening }
    await files.close()
    gate.continuation.yield()
    await #expect(throws: FilesProblem.notConnected) { try await task.value }
    try await eventually("nothing stays open") { await !files.isOpening && (channel.sent.withLock { $0.isEmpty } || channel.isClosed.withLock { $0 }) }
  }

  @Test func refusedThenAllowed() async throws {
    let device = Device(), files = device.files()
    device.refusal.withLock { $0 = .refused("No permission") }
    await #expect(throws: FilesProblem.refused("No permission")) { try await files.storages() }
    device.refusal.withLock { $0 = nil }
    #expect(try await files.storages().count == 1)
  }
}
