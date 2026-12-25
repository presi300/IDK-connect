import Foundation

/// Keeps notification icons on disk, in one folder per device.
public final class IconStore: Sendable {
  private static let most = 500
  private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private let folder: URL

  public init(folder: URL) { self.folder = folder }

  public func url(for hash: String, device: String) -> URL? {
    guard let file = file(hash, device), FileManager.default.fileExists(atPath: file.path) else { return nil }
    return file
  }

  /// Returns nil if it isn't a PNG or can't be saved.
  public func save(_ png: [UInt8], hash: String, device: String) -> URL? {
    guard png.starts(with: Self.signature), let file = file(hash, device) else { return nil }
    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try Data(png).write(to: file, options: .atomic)
    } catch { return nil }
    removeOldest(in: file.deletingLastPathComponent())
    return file
  }

  public func removeAll(for device: String) {
    guard DeviceRules.isValidID(device) else { return }
    try? FileManager.default.removeItem(at: folder.appending(path: device))
  }

  private func file(_ hash: String, _ device: String) -> URL? {
    // Both come from the device, and become part of a path.
    guard DeviceRules.isValidID(device), !hash.isEmpty, hash.utf8.allSatisfy({ "0123456789abcdef".utf8.contains($0) }) else { return nil }
    return folder.appending(path: device).appending(path: "\(hash).png")
  }

  private func removeOldest(in folder: URL) {
    let key = URLResourceKey.contentModificationDateKey
    guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key]), files.count > Self.most else { return }
    let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }.sorted { $0.1 < $1.1 }
    for (file, _) in dated.prefix(files.count - Self.most) { try? FileManager.default.removeItem(at: file) }
  }
}
