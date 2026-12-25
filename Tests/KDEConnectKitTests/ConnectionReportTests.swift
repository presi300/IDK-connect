import Foundation
import KDEConnectKit
import SimulatedPhone
import Testing

/// Counting reconnections, so that nobody has to with a stopwatch.
@Suite(.timeLimit(.minutes(1)))
struct ConnectionReportTests {
  private func report(_ log: String) throws -> [String] {
    let file = FileManager.default.temporaryDirectory.appending(path: "idk-log-\(UUID().uuidString)")
    try log.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/connection-report").standardizedFileURL
    let process = Process(), output = Pipe()
    (process.executableURL, process.arguments, process.standardOutput) = (script, [file.path], output)
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return text.split(separator: "\n").map(String.init)
  }

  @Test func countsReconnections() throws {
    let lines = try report("""
      2026-12-25T10:00:00.000+0100 started
      2026-12-25T10:00:00.100+0100 listening on port 1716
      2026-12-25T10:00:01.500+0100 [a] connected, we called it
      2026-12-25T10:05:00.000+0100 [a] disconnected: it stopped answering
      2026-12-25T10:05:12.250+0100 [a] connected, it called us
      2026-12-25T23:59:58.000+0100 the Mac woke
      2026-12-25T23:59:58.001+0100 [a] disconnected: the Mac slept
      2026-12-25T23:59:59.000+0100 [a] connection failed: timed out
      2026-12-26T00:00:02.000+0100 [a] connected, we called it
      2026-12-26T00:00:03.000+0100 [a] connected, it called us, replacing the old connection
      2026-12-26T08:00:00.000+0100 the Mac woke
      2026-12-26T08:00:00.001+0100 [a] disconnected: the Mac slept
      2026-12-26T08:00:30.000+0100 the Mac woke
      2026-12-26T08:00:31.000+0100 [a] connected, we called it
      2026-12-26T09:00:00.000+0100 [a] disconnected: its features changed
      2026-12-26T09:00:00.500+0100 [a] connected, we called it
      2026-12-26T10:00:00.000+0100 the network changed
      """)
    #expect(lines == [
      "2026-12-25 10:00:00  started              1.5 s",
      "2026-12-25 10:05:00  connection lost     12.2 s  it stopped answering",
      "2026-12-25 23:59:58  the Mac woke         4.0 s",
      "2026-12-26 08:00:00  the Mac woke         never",
      "2026-12-26 08:00:30  the Mac woke         1.0 s",
      "2026-12-26 10:00:00  network changed      never",
      "started: 1 of 1 reconnected, slowest 1.5 s",
      "connection lost: 1 of 1 reconnected, slowest 12.2 s",
      "the Mac woke: 2 of 3 reconnected, slowest 4.0 s",
      "network changed: 0 of 1 reconnected",
    ])
  }

  @Test func emptyLog() throws { #expect(try report("") == ["nothing to count"]) }

  @Test func logSaysWhatHappened() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.handle(.networkChanged(addresses: ["127.0.0.1"]))
    #expect(await !harness.log.text().contains("network changed"), "the connection is unharmed")
    await harness.manager.handle(.woke)
    await harness.manager.handle(.networkChanged(addresses: ["127.0.0.1"]))
    let events = await harness.log.text().split(separator: "\n").map { $0.drop { $0 != " " }.dropFirst() }
    #expect(events.first == "started")
    #expect(events.contains("the Mac woke") && events.contains("the network changed"))
    await harness.manager.stop()
    await phone.stop()
  }
}
