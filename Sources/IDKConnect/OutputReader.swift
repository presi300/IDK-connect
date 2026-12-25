import Foundation
import KDEConnectKit
import Synchronization

/// Turns what a program writes into lines, up to a limit. It reads on after that, or the program would get stuck.
final class OutputReader: Sendable {
  static let mostLines = 200, longestLine = 1000

  let output = Pipe(), errors = Pipe()
  let lines: AsyncStream<CommandOutput>
  private let continuation: AsyncStream<CommandOutput>.Continuation

  private struct State {
    /// The start of a line, of `output` and of `errors`.
    var rest = [Data(), Data()]
    var isOpen = [true, true]
    var count = 0
    var hasEnded = false
  }
  private let state = Mutex(State())

  init() {
    (lines, continuation) = AsyncStream<CommandOutput>.makeStream()
    for (index, pipe) in [output, errors].enumerated() {
      pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
        let data = handle.availableData
        if data.isEmpty { handle.readabilityHandler = nil }
        self?.take(data, index)
      }
    }
  }

  /// Call this once the program has ended. What it left running may keep the pipes open, so this doesn't wait long.
  func finish() async {
    let end = ContinuousClock.now + .milliseconds(500)
    while state.withLock({ $0.isOpen.contains(true) }), ContinuousClock.now < end {
      // Also when cancelled, since there may be something left to read.
      await Task.detached { try? await Task.sleep(for: .milliseconds(5)) }.value
    }
    self.end()
  }

  func end() {
    for pipe in [output, errors] { pipe.fileHandleForReading.readabilityHandler = nil }
    state.withLock { state in
      guard !state.hasEnded else { return }
      for index in 0...1 where !state.rest[index].isEmpty { tell([state.rest[index]], index, &state) }
      state.hasEnded = true
      continuation.finish()
    }
  }

  private func take(_ data: Data, _ index: Int) {
    state.withLock { state in
      guard !state.hasEnded else { return }
      guard !data.isEmpty else {
        state.isOpen[index] = false
        return
      }
      var parts = (state.rest[index] + data).split(separator: 0x0A, omittingEmptySubsequences: false)
      // A character has at most 4 bytes in most text, and only the start of a long line is needed.
      state.rest[index] = Data(parts.removeLast().prefix(Self.longestLine * 4))
      if !parts.isEmpty { tell(parts, index, &state) }
    }
  }

  private func tell(_ parts: [Data], _ index: Int, _ state: inout State) {
    guard state.count <= Self.mostLines else { return }
    var lines = parts.prefix(Self.mostLines - state.count).map { String(String(decoding: $0, as: UTF8.self).prefix(Self.longestLine)) }
    state.count += parts.count
    if state.count > Self.mostLines { lines.append("…") }
    continuation.yield(CommandOutput(lines: lines, isError: index == 1))
  }
}
