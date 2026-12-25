import Foundation
import KDEConnectKit
import Synchronization
import Testing
@testable import IDKConnect

@Suite(.timeLimit(.minutes(1)))
struct MacPlayerListTests {
  @Test func readsALine() throws {
    let line = #"[{"app":"music","name":"Music","isPlaying":true,"title":"A \"song\"\nü","artist":"Ann","length":200.5,"position":12,"rate":1.5,"measured":1000.5},{"app":"video","isPlaying":false,"rate":0}]"#
    var player = MacPlayer(app: "music", name: "Music", isPlaying: true)
    (player.title, player.artist, player.length, player.position, player.rate) = ("A \"song\"\nü", "Ann", 200.5, 12, 1.5)
    player.measured = Date(timeIntervalSince1970: 1000.5)
    #expect(MacPlayerList.parse(Data(line.utf8)) == [player, MacPlayer(app: "video", name: "", isPlaying: false)])
    #expect(MacPlayerList.parse(Data("[]".utf8)) == [])
    for bad in ["null", "", "{}", "[1]", "nonsense"] { #expect(MacPlayerList.parse(Data(bad.utf8)) == nil) }
  }

  private final class Seen: Sendable {
    private let state = Mutex<[[MacPlayer]]>([])
    var all: [[MacPlayer]] { state.withLock { $0 } }
    var apps: [String] { all.compactMap { $0.first?.app } }
    func add(_ players: [MacPlayer]) { state.withLock { $0.append(players) } }
  }
  private func listen(to list: MacPlayerList, _ seen: Seen) -> Task<Void, Never> { Task { for await players in list.updates() { seen.add(players) } } }

  /// Tells its process ID as the app's name, and then each command it gets.
  private static let echo = #"echo "[{\"app\":\"$$\",\"isPlaying\":true}]"; while read -r line; do echo "[{\"app\":\"$line\",\"isPlaying\":true}]"; done"#

  @Test func oneProgramForAllThatEndsWithTheLast() async throws {
    let list = MacPlayerList(program: "/bin/sh", arguments: ["-c", Self.echo]), seen = Seen()
    let listeners = (0..<2).map { _ in listen(to: list, seen) }
    try await eventually { seen.apps.count == 2 }
    let pid = try #require(Set(seen.apps).count == 1 ? pid_t(seen.apps[0]) : nil, "one program for both")
    await list.send(.pause, to: "com.example.music")
    await list.send(.pause, to: "two words")
    await list.send(.playPause, to: "last")
    try await eventually { seen.apps.count == 6 }
    #expect(Set(seen.apps.suffix(4)) == ["pause com.example.music", "playPause last"])
    listeners[0].cancel()
    try await Task.sleep(for: .milliseconds(100))
    #expect(kill(pid, 0) == 0)
    listeners[1].cancel()
    try await eventually { kill(pid, 0) != 0 }
    await list.send(.play, to: "nobody")
  }

  @Test(arguments: ["exit 1", "echo nonsense"]) func emptyIfTheProgramFails(script: String) async throws {
    let list = MacPlayerList(program: "/bin/sh", arguments: ["-c", script]), seen = Seen()
    let listener = listen(to: list, seen)
    try await eventually { seen.all == [[]] }
    await list.send(.play, to: "nobody")
    listener.cancel()
  }

  /// Only that macOS answers in the way that is expected, which a missing helper would not. What plays stays private.
  @Test func realHelperAnswers() async throws {
    let helper = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/MediaHelper.dylib")
    #expect(FileManager.default.fileExists(atPath: helper.path), "scripts/test builds it")
    let process = Process(), output = Pipe(), input = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/perl")
    process.arguments = ["-e", MacPlayerList.script, helper.path]
    (process.standardInput, process.standardOutput) = (input, output)
    try process.run()
    let line = await Task.detached { output.fileHandleForReading.availableData }.value
    let isUnderstood = MacPlayerList.parse(line.split(separator: 0x0A).first.map { Data($0) } ?? Data()) != nil
    #expect(isUnderstood)
    try input.fileHandleForWriting.close()
    try await eventually { !process.isRunning }
    #expect(process.terminationStatus == 0)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(condition())
  }
}
