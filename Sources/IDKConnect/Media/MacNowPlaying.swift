import Foundation
import KDEConnectKit
import Synchronization

/// Knows what Control Center shows as playing. macOS has no public way to ask, and since 15.4 it answers only Apple's own
/// programs, so this asks through `osascript`. If a later macOS stops that, nothing is known, and everything else goes on.
///
/// The program runs only while someone listens. One object lives as long as the app.
final class MacNowPlaying: NowPlayingSource {
  private struct State {
    var streams: [Int: AsyncStream<MacPlayer?>.Continuation] = [:]
    var nextID = 0
    /// nil until the first answer.
    var latest: MacPlayer??
    var asking: Task<Void, Never>?
  }
  private let state = Mutex(State())
  private let arguments: [String]

  /// Part of the app.
  static var coverReader: String { Bundle.main.bundleURL.appending(path: "Contents/Frameworks/CoverReader.dylib").path }

  init(script: String = MacNowPlaying.script(coverReader: MacNowPlaying.coverReader)) { arguments = ["-l", "JavaScript", "-e", script] }

  deinit { state.withLock { $0.asking?.cancel() } }

  func updates() -> AsyncStream<MacPlayer?> {
    let (stream, continuation) = AsyncStream<MacPlayer?>.makeStream()
    let id = state.withLock { state in
      state.nextID += 1
      state.streams[state.nextID] = continuation
      if let latest = state.latest { continuation.yield(latest) }
      if state.asking == nil { state.asking = Task { [weak self, arguments] in await Self.ask(arguments) { self?.tell($0) } } }
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in self?.leave(id) }
    return stream
  }

  private func leave(_ id: Int) {
    state.withLock { state in
      state.streams[id] = nil
      guard state.streams.isEmpty else { return }
      state.asking?.cancel()
      (state.asking, state.latest) = (nil, nil)
    }
  }

  private func tell(_ player: MacPlayer?) {
    state.withLock { state in
      // What a program that was just stopped still says is old.
      guard !Task.isCancelled else { return }
      state.latest = .some(player)
      for stream in state.streams.values { stream.yield(player) }
    }
  }

  private static func ask(_ arguments: [String], tell: (MacPlayer?) -> Void) async {
    while !Task.isCancelled {
      for await line in lines(of: arguments) { tell(parse(line)) }
      if Task.isCancelled { return }
      tell(nil)
      try? await Task.sleep(for: .seconds(30))
    }
  }

  /// Ends the program when nobody reads on.
  private static func lines(of arguments: [String]) -> AsyncStream<Data> {
    let (stream, continuation) = AsyncStream<Data>.makeStream()
    let process = Process(), pipe = Pipe(), rest = Mutex(Data())
    process.executableURL = URL(filePath: "/usr/bin/osascript")
    process.arguments = arguments
    (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, pipe, FileHandle.nullDevice)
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
      return stream
    }
    continuation.onTermination = { _ in if process.isRunning { process.terminate() } }
    return stream
  }

  // MARK: What it says

  private struct Line: Decodable {
    let app: String
    let isPlaying: Bool
    let title, artist, album, cover: String?
    let length, position, measured, rate: Double?
  }

  static func parse(_ line: Data) -> MacPlayer? {
    guard let line = try? JSONDecoder().decode(Line.self, from: line) else { return nil }
    var player = MacPlayer(app: line.app, isPlaying: line.isPlaying)
    (player.title, player.artist, player.album) = (line.title ?? "", line.artist ?? "", line.album ?? "")
    (player.length, player.position) = (line.length ?? 0, line.position ?? 0)
    if let measured = line.measured { player.measured = Date(timeIntervalSince1970: measured / 1000) }
    if let rate = line.rate, rate > 0 { player.rate = rate }
    player.cover = line.cover.flatMap(picture)
    return player
  }

  /// It comes from any app or website, so only what devices surely can show.
  private static func picture(_ text: String) -> Data? {
    guard text.utf8.count < 3_000_000, let data = Data(base64Encoded: text), data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
    return data
  }

  /// Looks twice a second, and writes a line whenever something has changed. It ends by itself once the app is gone.
  ///
  /// The cover comes with the help of `Helper/CoverReader.m`. Without it, everything else still works.
  static func script(coverReader: String) -> String { """
    ObjC.import('Foundation');
    ObjC.bindFunction('getppid', ['int', []]);
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    try {
      ObjC.bindFunction('dlopen', ['void *', ['char *', 'int']]);
      $.dlopen(\(quoted(coverReader)), 1);
    } catch (error) {}
    const reader = $.NSClassFromString('IDKCoverReader');
    const request = $.NSClassFromString('MRNowPlayingRequest');
    const output = $.NSFileHandle.fileHandleWithStandardOutput;
    const parent = $.getppid();
    // Apps often have the new cover only a moment after the new title, and at first a small one. So this asks for 5 seconds.
    let song = '', asked = 0, cover = null;
    function findCover(newSong) {
      if (newSong !== song) [song, asked, cover] = [newSong, 0, null];
      if (asked >= 10) return cover;
      asked += 1;
      try {
        const found = ObjC.unwrap(reader.read(600));
        if (typeof found === 'string') cover = found;
      } catch (error) {}
      return cover;
    }
    function look() {
      try {
        const app = ObjC.unwrap(request.localNowPlayingPlayerPath.client.bundleIdentifier);
        if (!app) return null;
        const info = request.localNowPlayingItem.nowPlayingInfo;
        const get = (key, type) => {
          const value = ObjC.unwrap(info.objectForKey('kMRMediaRemoteNowPlayingInfo' + key));
          return typeof value === type ? value : null;
        };
        const measured = ObjC.unwrap(info.objectForKey('kMRMediaRemoteNowPlayingInfoTimestamp'));
        const texts = { title: get('Title', 'string'), artist: get('Artist', 'string'), album: get('Album', 'string') };
        return {
          app: app, isPlaying: !!request.localIsPlaying, title: texts.title, artist: texts.artist, album: texts.album,
          cover: findCover(JSON.stringify([app, texts, get('ArtworkIdentifier', 'string')])),
          length: get('Duration', 'number'), position: get('ElapsedTime', 'number'), rate: get('PlaybackRate', 'number'),
          measured: measured instanceof Date ? measured.getTime() : null
        };
      } catch (error) { return null; }
    }
    let last = '';
    while ($.getppid() === parent) {
      const line = JSON.stringify(look());
      if (line !== last) {
        last = line;
        output.writeData($(line + '\\n').dataUsingEncoding($.NSUTF8StringEncoding));
      }
      delay(0.5);
    }
    """
  }

  /// As JavaScript writes it.
  private static func quoted(_ text: String) -> String { String(decoding: (try? JSONEncoder().encode(text)) ?? Data("''".utf8), as: UTF8.self) }
}
