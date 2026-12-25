import Foundation
import KDEConnectKit

/// One of the user's shortcuts.
struct Shortcut: Equatable, Identifiable, Sendable {
  let id: String
  let name: String
}

struct MacCommandRunner: CommandRunner {
  private static let shortcuts = "/usr/bin/shortcuts"

  func run(_ action: MacCommand.Action, output: @escaping @Sendable (CommandOutput) async -> Void) async -> Bool {
    switch action {
    case .lockScreen: Self.lock()
    case .displayOff: await Self.start("/usr/bin/pmset", ["displaysleepnow"])
    case .screenSaver: await Self.start("/usr/bin/open", ["/System/Library/CoreServices/ScreenSaverEngine.app"])
    case .shortcut(let id): await Self.start(Self.shortcuts, ["run", id])
    // As in a new Terminal window, so that it finds the same programs.
    case .custom(let line): await Self.start("/bin/zsh", ["-lc", line], lines: output)
    }
  }

  /// macOS has no public way to do this.
  private static func lock() -> Bool {
    typealias Lock = @convention(c) () -> Int32
    guard let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
          let function = dlsym(library, "SACLockScreenImmediate") else { return false }
    return unsafeBitCast(function, to: Lock.self)() == 0
  }

  /// Returns whether the program ended well. Cancelling the task ends it.
  static func start(_ path: String, _ arguments: [String], output: Pipe? = nil, lines: (@Sendable (CommandOutput) async -> Void)? = nil) async -> Bool {
    let process = Process()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output ?? FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.currentDirectoryURL = .homeDirectory
    let reader = lines.map { _ in OutputReader() }
    if let reader { (process.standardOutput, process.standardError) = (reader.output, reader.errors) }
    let (ends, continuation) = AsyncStream<Bool>.makeStream()
    process.terminationHandler = { ended in
      continuation.yield(ended.terminationReason == .exit && ended.terminationStatus == 0)
      continuation.finish()
    }
    guard !Task.isCancelled, (try? process.run()) != nil else {
      reader?.end()
      return false
    }
    let id = process.processIdentifier
    let telling = Task {
      guard let reader, let lines else { return }
      for await some in reader.lines { await lines(some) }
    }
    let isGood = await withTaskCancellationHandler {
      for await isGood in ends { return isGood }
      return false
    } onCancel: {
      // Also what it has started itself. Each gets a group of its own.
      if process.isRunning, getpgid(id) == id { kill(-id, SIGTERM) } else if process.isRunning { process.terminate() }
    }
    await reader?.finish()
    await telling.value
    return isGood
  }

  static func allShortcuts() async -> [Shortcut] {
    let pipe = Pipe()
    // Read while it writes, or a long list would fill the pipe and never end.
    let reading = Task.detached { (try? pipe.fileHandleForReading.readToEnd()) ?? Data() }
    guard await start(shortcuts, ["list", "--show-identifiers"], output: pipe) else {
      try? pipe.fileHandleForWriting.close()
      return []
    }
    return parse(String(decoding: await reading.value, as: UTF8.self))
  }

  /// Each line is a name and, in brackets, its identifier.
  static func parse(_ list: String) -> [Shortcut] {
    list.split(separator: "\n").compactMap { line in
      guard let match = line.wholeMatch(of: /(.+) \(([0-9A-Fa-f-]{36})\)/) else { return nil }
      return Shortcut(id: String(match.2), name: String(match.1))
    }
  }
}
