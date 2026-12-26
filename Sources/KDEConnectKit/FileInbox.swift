import CoreServices
import Darwin
import Foundation
import NIOCore

public enum InboxError: Error, Equatable { case noAccess, diskFull, cannotSave }

/// Where received files go. They are written to a folder of our own and moved to Downloads once complete.
public actor FileInbox {
  private static let prefix = "idkconnect-"
  /// A Mac without any free space stops working properly.
  private static let reserve: Int64 = 100_000_000
  private let incoming: URL
  private let downloads: URL
  private let freeSpace: @Sendable (URL) throws -> Int64

  public init(incoming: URL, downloads: URL, freeSpace: @escaping @Sendable (URL) throws -> Int64 = FileInbox.freeSpace) {
    self.incoming = incoming
    self.downloads = downloads
    self.freeSpace = freeSpace
  }

  public static let freeSpace: @Sendable (URL) throws -> Int64 = { folder in
    let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
    // The first one is 0 on volumes that don't know it.
    return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
  }

  /// Deletes what a crash has left. Call this before any file is received.
  public func removeLeftovers() {
    for name in (try? FileManager.default.contentsOfDirectory(atPath: incoming.path)) ?? [] where name.hasPrefix(Self.prefix) {
      try? FileManager.default.removeItem(at: incoming.appending(path: name))
    }
  }

  /// Throws if the file couldn't be saved later anyway.
  public func begin(name: String?, size: Int64?) throws -> IncomingFile {
    do {
      try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    } catch { throw InboxError.cannotSave }
    // Asks macOS for access, if it hasn't been given yet. Checking permissions alone doesn't.
    let probe = downloads.appending(path: ".\(Self.prefix)\(UUID().uuidString)")
    close(try create(probe))
    unlink(probe.path)
    if let size {
      for folder in [incoming, downloads] {
        guard let free = try? freeSpace(folder), free - Self.reserve >= size else { throw InboxError.diskFull }
      }
    }
    let file = incoming.appending(path: Self.prefix + UUID().uuidString)
    return IncomingFile(file: file, descriptor: try create(file), name: receivedName(name), downloads: downloads)
  }

  public func save(_ bytes: [UInt8], name: String, modified: Date?) async throws -> URL {
    let file = try begin(name: name, size: Int64(bytes.count))
    do { try await file.write(ByteBuffer(bytes: bytes)) } catch {
      await file.discard()
      throw error
    }
    return try await file.finish(modified: modified)
  }
}

/// A file that is arriving.
public actor IncomingFile {
  private let file: URL
  private let name: String
  private let downloads: URL
  private var descriptor: Int32?

  init(file: URL, descriptor: Int32, name: String, downloads: URL) {
    self.file = file
    self.descriptor = descriptor
    self.name = name
    self.downloads = downloads
  }

  public func write(_ buffer: ByteBuffer) throws {
    guard let descriptor else { throw InboxError.cannotSave }
    try buffer.withUnsafeReadableBytes { bytes in
      var rest = bytes[...]
      while !rest.isEmpty {
        let count = Darwin.write(descriptor, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw saveError(errno) }
        rest = rest.dropFirst(count)
      }
    }
  }

  /// Moves it to Downloads under a name that is free, and returns where it is.
  public func finish(modified: Date?) throws -> URL {
    guard let descriptor else { throw InboxError.cannotSave }
    do {
      if let modified, modified <= .now {
        let time = timeval(tv_sec: Int(modified.timeIntervalSince1970), tv_usec: 0)
        _ = [time, time].withUnsafeBufferPointer { futimes(descriptor, $0.baseAddress) }
      }
      fchmod(descriptor, 0o644)
      close(descriptor)
      self.descriptor = nil
      // Makes macOS ask before opening a program that came this way.
      var values = URLResourceValues()
      values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "IDK Connect", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
      var file = file
      try file.setResourceValues(values)
      return try move()
    } catch {
      discard()
      throw error as? InboxError ?? .cannotSave
    }
  }

  public func discard() {
    if let descriptor { close(descriptor) }
    descriptor = nil
    unlink(file.path)
  }

  private func move() throws -> URL {
    if let target = try rename(file) { return target }
    // Another volume. Copy it there first, out of sight, so that it still appears all at once.
    let copy = downloads.appending(path: "." + file.lastPathComponent)
    defer { unlink(copy.path) }
    guard copyfile(file.path, copy.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL)) == 0 else { throw saveError(errno) }
    guard let target = try rename(copy) else { throw InboxError.cannotSave }
    unlink(file.path)
    return target
  }

  /// Returns nil if it is on another volume. Never replaces anything.
  private func rename(_ source: URL) throws -> URL? {
    for number in 1...10_000 {
      let target = downloads.appending(path: number == 1 ? name : numbered(name, number))
      if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
      switch errno {
      case EEXIST: continue
      case EXDEV: return nil
      case let code: throw saveError(code)
      }
    }
    throw InboxError.cannotSave
  }

  deinit { if let descriptor { close(descriptor) } }
}

private func create(_ file: URL) throws -> Int32 {
  let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard descriptor >= 0 else { throw saveError(errno) }
  return descriptor
}

private func saveError(_ code: Int32) -> InboxError {
  switch code {
  case ENOSPC, EDQUOT: .diskFull
  case EPERM, EACCES, EROFS: .noAccess
  default: .cannotSave
  }
}
