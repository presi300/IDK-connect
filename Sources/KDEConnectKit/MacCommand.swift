import Synchronization

/// Something the user lets a phone do on this Mac.
public struct MacCommand: Codable, Sendable, Equatable, Identifiable {
  public enum Action: Codable, Sendable, Hashable {
    case lockScreen, displayOff, screenSaver
    /// By the identifier that macOS gave it, since its name can change.
    case shortcut(id: String)
    /// What the user would type in Terminal. Only ever written on this Mac.
    case custom(line: String)
  }

  public let id: String
  public var name: String
  public var action: Action

  public init(id: String, name: String, action: Action) {
    self.id = id
    self.name = name
    self.action = action
  }
}

extension MacCommand.Action {
  public var title: String {
    switch self {
    case .lockScreen: "Lock the screen"
    case .displayOff: "Turn off the display"
    case .screenSaver: "Start the screen saver"
    case .shortcut: "Shortcut"
    case .custom: "Custom command"
    }
  }
}

public struct CommandOutput: Sendable, Equatable {
  public var lines: [String]
  public var isError: Bool

  public init(lines: [String], isError: Bool) {
    self.lines = lines
    self.isError = isError
  }
}

public protocol CommandRunner: Sendable {
  /// Returns whether it worked, once it is done. Cancelling the task stops it. `output` gets the lines it writes.
  func run(_ action: MacCommand.Action, output: @escaping @Sendable (CommandOutput) async -> Void) async -> Bool
}

/// The commands that phones can run. One list for all of them.
public final class CommandList: Sendable {
  private struct State {
    var commands: [MacCommand]
    var streams: [Int: AsyncStream<Void>.Continuation] = [:]
    var nextID = 0
  }
  private let state: Mutex<State>

  public init(_ commands: [MacCommand] = []) { state = Mutex(State(commands: commands)) }

  public var commands: [MacCommand] { state.withLock { $0.commands } }

  public func set(_ commands: [MacCommand]) {
    let streams = state.withLock { state -> [AsyncStream<Void>.Continuation] in
      guard state.commands != commands else { return [] }
      state.commands = commands
      return Array(state.streams.values)
    }
    for stream in streams { stream.yield() }
  }

  /// A new stream for each access.
  var changes: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      state.nextID += 1
      state.streams[state.nextID] = continuation
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.streams.removeValue(forKey: id) } }
    return stream
  }
}
