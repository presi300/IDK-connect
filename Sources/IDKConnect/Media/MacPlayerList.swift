import Foundation
import KDEConnectKit
import Synchronization

/// Knows the apps that play something, as Control Center does, and passes commands on to them. macOS has no public way to do
/// this, and since 15.4 it answers only Apple's own programs, so `Helper/MediaHelper.m` runs inside one. If a later macOS stops
/// that, the list is empty, and everything else goes on.
///
/// The program runs only while someone listens. One object lives as long as the app.
final class MacPlayerList: MacPlayers {
  private struct State {
    var streams: [Int: AsyncStream<[MacPlayer]>.Continuation] = [:]
    var nextID = 0
    /// nil until the first answer.
    var latest: [MacPlayer]?
    var asking: Task<Void, Never>?
    var input: FileHandle?
  }
  private let state = Mutex(State())
  private let program: String
  private let arguments: [String]

  /// Part of the app.
  static var helper: String { Bundle.main.bundleURL.appending(path: "Contents/Frameworks/MediaHelper.dylib").path }

  static let script = """
    use DynaLoader;
    my $library = DynaLoader::dl_load_file($ARGV[0], 0) or exit 1;
    my $function = DynaLoader::dl_find_symbol($library, "media_helper") or exit 1;
    DynaLoader::dl_install_xsub("main::run", $function);
    run();
    """

  convenience init(helper: String = MacPlayerList.helper) { self.init(program: "/usr/bin/perl", arguments: ["-e", Self.script, helper]) }


  init(program: String, arguments: [String]) {
    self.program = program
    self.arguments = arguments
  }

  deinit { state.withLock { $0.asking?.cancel() } }

  func updates() -> AsyncStream<[MacPlayer]> {
    let (stream, continuation) = AsyncStream<[MacPlayer]>.makeStream()
    let id = state.withLock { state in
      state.nextID += 1
      state.streams[state.nextID] = continuation
      if let latest = state.latest { continuation.yield(latest) }
      if state.asking == nil { state.asking = Task { [weak self, program, arguments] in await Self.ask(program, arguments) { self } } }
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in self?.leave(id) }
    return stream
  }

  func send(_ command: PlayerCommand, to app: String) async {
    // It comes from macOS, but would end the command if it had one of these.
    guard !app.contains(where: \.isWhitespace) else { return }
    state.withLock { try? $0.input?.write(contentsOf: Data("\(command.rawValue) \(app)\n".utf8)) }
  }

  private func leave(_ id: Int) {
    state.withLock { state in
      state.streams[id] = nil
      guard state.streams.isEmpty else { return }
      state.asking?.cancel()
      (state.asking, state.latest, state.input) = (nil, nil, nil)
    }
  }

  private func tell(_ players: [MacPlayer]) {
    state.withLock { state in
      // What a program that was just stopped still says is old.
      guard !Task.isCancelled else { return }
      state.latest = players
      for stream in state.streams.values { stream.yield(players) }
    }
  }

  private func use(_ input: FileHandle?) { state.withLock { if !Task.isCancelled { $0.input = input } } }

  private static func ask(_ program: String, _ arguments: [String], for list: () -> MacPlayerList?) async {
    var wait = Duration.seconds(30)
    while !Task.isCancelled {
      let run = Run(program, arguments)
      list()?.use(run.input)
      for await line in run.lines {
        guard let players = parse(line) else { continue }
        wait = .seconds(30)
        list()?.tell(players)
      }
      if Task.isCancelled { return }
      list()?.use(nil)
      list()?.tell([])
      // If it never works on this macOS, trying often would only cost battery.
      try? await Task.sleep(for: wait)
      wait = min(wait * 4, .seconds(3600))
    }
  }

  /// The program running once. It ends when its input does, after doing what it was told.
  private struct Run {
    let lines: AsyncStream<Data>
    let input: FileHandle

    init(_ program: String, _ arguments: [String]) {
      let (stream, continuation) = AsyncStream<Data>.makeStream()
      let process = Process(), toProgram = Pipe(), pipe = Pipe(), rest = Mutex(Data())
      (lines, input) = (stream, toProgram.fileHandleForWriting)
      // Otherwise writing to one that has just ended would end the app.
      _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
      process.executableURL = URL(filePath: program)
      process.arguments = arguments
      // The user's settings for perl must not change what it does.
      process.environment = [:]
      (process.standardInput, process.standardOutput, process.standardError) = (toProgram, pipe, FileHandle.nullDevice)
      pipe.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty else {
          handle.readabilityHandler = nil
          return continuation.finish()
        }
        rest.withLock { rest in
          var parts = (rest + data).split(separator: 0x0A, omittingEmptySubsequences: false)
          rest = Data(parts.removeLast())
          for part in parts { continuation.yield(Data(part)) }
        }
      }
      guard (try? process.run()) != nil else {
        pipe.fileHandleForReading.readabilityHandler = nil
        continuation.finish()
        return
      }
      continuation.onTermination = { [input] _ in
        try? input.close()
        // One that hangs doesn't notice.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
      }
    }
  }

  // MARK: What it says

  private struct Line: Decodable {
    let app: String
    let isPlaying: Bool
    let name, title, artist, album: String?
    let length, position, measured, rate: Double?
  }

  static func parse(_ line: Data) -> [MacPlayer]? {
    guard let lines = try? JSONDecoder().decode([Line].self, from: line) else { return nil }
    return lines.map { line in
      var player = MacPlayer(app: line.app, name: line.name ?? "", isPlaying: line.isPlaying)
      (player.title, player.artist, player.album) = (line.title ?? "", line.artist ?? "", line.album ?? "")
      (player.length, player.position) = (line.length ?? 0, line.position ?? 0)
      if let measured = line.measured { player.measured = Date(timeIntervalSince1970: measured) }
      if let rate = line.rate, rate > 0 { player.rate = rate }
      return player
    }
  }
}
