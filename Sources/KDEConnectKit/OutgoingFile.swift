import Darwin
import Foundation
import NIOCore
import Synchronization

/// A file as it was when the user chose it.
struct ChosenFile: Sendable, Equatable {
  let url: URL
  let size: Int64

  init(_ url: URL) throws(TransferError) {
    var info = stat()
    // Follows links.
    guard stat(url.path, &info) == 0 else { throw .cannotRead }
    guard info.st_mode & S_IFMT != S_IFDIR else { throw .isFolder }
    guard info.st_mode & S_IFMT == S_IFREG, access(url.path, R_OK) == 0 else { throw .cannotRead }
    self.url = url
    size = info.st_size
  }
}

/// Reads a file that is being sent, and notices if it changes meanwhile.
final class OutgoingFile: Sendable {
  let size: Int64
  let modified: timespec
  private let descriptor: Int32
  private let position = Mutex<Int64>(0)

  init(_ url: URL) throws(TransferError) {
    descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw .cannotRead }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)
      throw .cannotRead
    }
    size = info.st_size
    modified = info.st_mtimespec
  }

  deinit { close(descriptor) }

  /// Doesn't hand out the last bytes of a file that has changed, so the device can't take it for complete.
  func read(_ count: Int) async throws -> ByteBuffer? {
    // On a thread that may be blocked: a file in iCloud is downloaded first. Cancelling doesn't wait for that.
    let answer = Mutex<CheckedContinuation<ByteBuffer?, any Error>?>(nil)
    let finish: @Sendable (Result<ByteBuffer?, any Error>) -> Void = { result in
      answer.withLock { answer in
        defer { answer = nil }
        return answer
      }?.resume(with: result)
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        answer.withLock { $0 = continuation }
        if Task.isCancelled { return finish(.failure(CancellationError())) }
        DispatchQueue.global(qos: .userInitiated).async { [self] in finish(Result { try readNow(count) }) }
      }
    } onCancel: {
      finish(.failure(CancellationError()))
    }
  }

  private func readNow(_ count: Int) throws -> ByteBuffer? {
    try position.withLock { position in
      var buffer = ByteBufferAllocator().buffer(capacity: count)
      let got = buffer.writeWithUnsafeMutableBytes(minimumWritableBytes: count) { pread(descriptor, $0.baseAddress, count, position) }
      guard got >= 0 else { throw TransferError.cannotRead }
      position += Int64(got)
      if got == 0 || position >= size {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size == size, position == size,
              info.st_mtimespec.tv_sec == modified.tv_sec, info.st_mtimespec.tv_nsec == modified.tv_nsec else { throw TransferError.changed }
      }
      return buffer
    }
  }
}
