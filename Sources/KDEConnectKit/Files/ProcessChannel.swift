import Foundation
import Synchronization

/// Bytes in both directions, such as the input and output of a program.
public protocol ByteChannel: Sendable {
  func write(_ bytes: [UInt8]) async throws
  /// Ends with the reason if there is one.
  var incoming: AsyncThrowingStream<[UInt8], any Error> { get }
  func close() async
}

/// A program of macOS whose input and output are the channel.
final class ProcessChannel: ByteChannel {
  let incoming: AsyncThrowingStream<[UInt8], any Error>
  private let process: Process
  private let input: FileHandle
  private let writing = DispatchQueue(label: "dev.idkconnect.program.input")
  private let isClosed = Mutex(false)
  private static let longestComplaint = 8192

  var isRunning: Bool { process.isRunning }
  var id: Int32 { process.processIdentifier }

  /// `reason` turns what the program wrote to its error output into why it ended.
  init(_ path: String, _ arguments: [String], environment: [String: String] = [:], reason: @escaping @Sendable (String) -> (any Error)? = { _ in nil }) throws {
    let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = URL(filePath: "/")
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    let (incoming, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
    self.incoming = incoming
    self.process = process
    self.input = input.fileHandleForWriting
    // Otherwise writing to a program that has ended would end this app.
    _ = fcntl(self.input.fileDescriptor, F_SETNOSIGPIPE, 1)
    try process.run()

    let complaint = Mutex(Data()), complained = DispatchGroup()
    let errorOutput = errors.fileHandleForReading, normalOutput = output.fileHandleForReading
    DispatchQueue.global().async(group: complained) {
      // Read to the end, or the program would wait for room.
      while let data = try? errorOutput.read(upToCount: 4096), !data.isEmpty { complaint.withLock { if $0.count < Self.longestComplaint { $0 += data } } }
    }
    Thread.detachNewThread {
      while true {
        let data = normalOutput.availableData
        if data.isEmpty { break }
        continuation.yield(Array(data))
      }
      process.waitUntilExit()
      complained.wait()
      continuation.finish(throwing: reason(complaint.withLock { String(decoding: $0, as: UTF8.self) }))
    }
  }

  func write(_ bytes: [UInt8]) async throws {
    try await withCheckedThrowingContinuation { continuation in
      writing.async { [input] in continuation.resume(with: Result { try input.write(contentsOf: Data(bytes)) }) }
    }
  }

  func close() async {
    guard isClosed.withLock({ let was = $0; $0 = true; return !was }) else { return }
    if process.isRunning { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
  }
  deinit { if process.isRunning { process.terminate() } }
}
