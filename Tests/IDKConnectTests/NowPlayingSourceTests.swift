import Foundation
import KDEConnectKit
import Synchronization
import Testing
@testable import IDKConnect

@Suite(.timeLimit(.minutes(1)))
struct NowPlayingSourceTests {
  @Test func readsALine() throws {
    let full = #"{"app":"music","isPlaying":true,"title":"A \"song\"\nü","artist":"Ann","album":null,"length":200.5,"position":12,"rate":1.5,"measured":1000000}"#
    var player = MacPlayer(app: "music", isPlaying: true)
    (player.title, player.artist, player.length, player.position, player.rate) = ("A \"song\"\nü", "Ann", 200.5, 12, 1.5)
    player.measured = Date(timeIntervalSince1970: 1000)
    #expect(MacNowPlaying.parse(Data(full.utf8)) == player)
    #expect(MacNowPlaying.parse(Data(#"{"app":"music","isPlaying":false}"#.utf8)) == MacPlayer(app: "music", isPlaying: false))
    for bad in ["null", "", "{}", "[1]", "nonsense"] { #expect(MacNowPlaying.parse(Data(bad.utf8)) == nil) }
  }

  @Test func coversMustBePictures() {
    func cover(_ data: Data) -> Data? { MacNowPlaying.parse(Data(#"{"app":"a","isPlaying":true,"cover":"\#(data.base64EncodedString())"}"#.utf8))?.cover }
    for good in [Data([0xFF, 0xD8, 0xFF, 1]), Data([0x89, 0x50, 0x4E, 0x47, 1])] { #expect(cover(good) == good) }
    for bad in [Data(), Data("<svg>".utf8), Data([0xFF, 0xD8, 0xFF]) + Data(count: 3_000_000)] { #expect(cover(bad) == nil) }
    #expect(MacNowPlaying.parse(Data(#"{"app":"a","isPlaying":true,"cover":"?"}"#.utf8)) == MacPlayer(app: "a", isPlaying: true))
  }

  /// The library that scripts/test builds.
  private static let coverReader = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/CoverReader.dylib").path

  /// Whether there is a cover now depends on what plays, so only that the library is found and called.
  @Test func coverReaderLoads() async throws {
    let script = MacNowPlaying.script(coverReader: Self.coverReader).components(separatedBy: "const request")[0]
      + "const found = reader.read(600); JSON.stringify([typeof found, ObjC.unwrap($.NSStringFromClass(reader))])"
    let process = Process(), output = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-e", script]
    process.standardOutput = output
    try process.run()
    let text = await Task.detached { String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
    #expect(text.contains("IDKCoverReader"))
  }

  /// Tells its process ID as the app's name, then goes on running.
  private static let running = """
    ObjC.import('Foundation');
    ObjC.bindFunction('getpid', ['int', []]);
    const output = $.NSFileHandle.fileHandleWithStandardOutput;
    output.writeData($(JSON.stringify({ app: String($.getpid()), isPlaying: true }) + '\\n').dataUsingEncoding(4));
    delay(30);
    """

  private final class Apps: Sendable {
    private let state = Mutex<[String]>([])
    var all: [String] { state.withLock { $0 } }
    func add(_ app: String) { state.withLock { $0.append(app) } }
  }
  private func listen(to source: MacNowPlaying, _ apps: Apps) -> Task<Void, Never> {
    Task { for await player in source.updates() { if let player { apps.add(player.app) } } }
  }

  @Test func oneProgramForAllThatEndsWithTheLast() async throws {
    let source = MacNowPlaying(script: Self.running)
    let apps = Apps()
    let listeners = (0..<2).map { _ in listen(to: source, apps) }
    try await eventually { apps.all.count == 2 }
    let pid = try #require(Set(apps.all).count == 1 ? pid_t(apps.all[0]) : nil, "one program for both")
    listeners[0].cancel()
    try await Task.sleep(for: .milliseconds(100))
    #expect(kill(pid, 0) == 0)
    listeners[1].cancel()
    try await eventually { kill(pid, 0) != 0 }
  }

  @Test func saysNothingIfTheProgramFails() async throws {
    let source = MacNowPlaying(script: "throw 'no'")
    for await player in source.updates() {
      #expect(player == nil)
      return
    }
  }

  /// Only that macOS answers in the way that is expected. What plays stays private.
  @Test func realScriptAnswers() async {
    let source = MacNowPlaying()
    for await _ in source.updates() { return }
    Issue.record("no answer")
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(condition())
  }
}
