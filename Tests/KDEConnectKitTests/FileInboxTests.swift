import Foundation
import NIOCore
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct FileInboxTests {
  private let root = FileManager.default.temporaryDirectory.appending(path: "idk-inbox-\(UUID().uuidString)")
  private var incoming: URL { root.appending(path: "Incoming") }
  private var downloads: URL { root.appending(path: "Downloads") }
  private let inbox: FileInbox

  init() throws {
    try FileManager.default.createDirectory(at: root.appending(path: "Downloads"), withIntermediateDirectories: true)
    inbox = FileInbox(incoming: root.appending(path: "Incoming"), downloads: root.appending(path: "Downloads"), freeSpace: { _ in 200_000_000 })
  }

  private func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

  @discardableResult
  private func save(_ name: String?, _ text: String, modified: Date? = nil, in inbox: FileInbox? = nil) async throws -> URL {
    let file = try await (inbox ?? self.inbox).begin(name: name, size: Int64(text.utf8.count))
    if !text.isEmpty { try await file.write(ByteBuffer(string: text)) }
    return try await file.finish(modified: modified)
  }

  @Test func finishedFile() async throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let file = try await inbox.begin(name: "a.txt", size: 10)
    try await file.write(ByteBuffer(string: "Hello"))
    #expect(names(downloads).isEmpty && names(incoming).count == 1, "nothing half-finished in Downloads")
    try await file.write(ByteBuffer(string: "World"))
    let url = try await file.finish(modified: date)
    #expect(url.lastPathComponent == "a.txt" && names(downloads) == ["a.txt"] && names(incoming).isEmpty)
    #expect(try String(contentsOf: url, encoding: .utf8) == "HelloWorld")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect(attributes[.posixPermissions] as? Int == 0o644 && attributes[.modificationDate] as? Date == date)
    let quarantine = try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    #expect(quarantine?["LSQuarantineAgentName"] as? String == "IDK Connect")
  }

  @Test func aWholeFileAtOnce() async throws {
    let first = try await inbox.save(Array("Hello".utf8), name: "a.txt", modified: nil), second = try await inbox.save([], name: "a.txt", modified: nil)
    #expect(try String(contentsOf: first, encoding: .utf8) == "Hello" && second != first && names(downloads).count == 2 && names(incoming).isEmpty)
    await #expect(throws: InboxError.diskFull) { try await inbox.save([UInt8](repeating: 0, count: 101_000_000), name: "b", modified: nil) }
    #expect(names(incoming).isEmpty)
  }

  @Test func futureDatesAreIgnored() async throws {
    let url = try await save("a.txt", "a", modified: .now + 86_400)
    #expect(try #require(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) <= .now)
  }

  @Test func emptyFile() async throws {
    let url = try await save("empty", "")
    #expect(try Data(contentsOf: url).isEmpty)
  }

  @Test func neverReplaces() async throws {
    try await save("a.txt", "0")
    let texts = try await withThrowingTaskGroup(of: URL.self) { group in
      for number in 1...20 { group.addTask { try await save(number.isMultiple(of: 2) ? "a.txt" : "A.TXT", "\(number)") } }
      return try await group.reduce(into: ["0"]) { $0.append(try String(contentsOf: $1, encoding: .utf8)) }
    }
    #expect(Set(texts).count == 21 && names(downloads).count == 21)
    #expect(try String(contentsOf: downloads.appending(path: "a.txt"), encoding: .utf8) == "0")
  }

  @Test func leavesLinksAlone() async throws {
    let outside = root.appending(path: "outside")
    try FileManager.default.createSymbolicLink(at: downloads.appending(path: "a.txt"), withDestinationURL: outside)
    #expect(try await save("a.txt", "a").lastPathComponent == "a 2.txt")
    #expect(!FileManager.default.fileExists(atPath: outside.path))
  }

  @Test func nothingIsLeft() async throws {
    let file = try await inbox.begin(name: "a", size: nil)
    try await file.write(ByteBuffer(string: "a"))
    await file.discard()
    #expect(names(incoming).isEmpty && names(downloads).isEmpty)
    await #expect(throws: InboxError.self) { try await file.write(ByteBuffer(string: "b")) }
    await #expect(throws: InboxError.self) { try await file.finish(modified: nil) }

    // As after a crash. Only our own files go.
    _ = try await inbox.begin(name: "b", size: nil)
    try Data().write(to: incoming.appending(path: "other"))
    await FileInbox(incoming: incoming, downloads: downloads, freeSpace: { _ in 0 }).removeLeftovers()
    #expect(names(incoming) == ["other"] && names(downloads).isEmpty)
  }

  @Test func notEnoughSpace() async throws {
    await #expect(throws: InboxError.diskFull) { try await inbox.begin(name: "a", size: 100_000_001) }
    _ = try await inbox.begin(name: "a", size: 100_000_000)
    await #expect(throws: InboxError.diskFull) { try await inbox.begin(name: "a", size: .max) }
  }

  @Test func noAccess() async throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: downloads.path)
    await #expect(throws: InboxError.noAccess) { try await inbox.begin(name: "a", size: 1) }
    #expect(names(incoming).isEmpty)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: downloads.path)
  }

  /// A real one, 4 MB big.
  @Test func anotherVolume() async throws {
    func run(_ arguments: String...) throws {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/hdiutil")
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      try #require(process.terminationStatus == 0, "\(arguments)")
    }
    let image = root.appending(path: "small.dmg"), volume = root.appending(path: "volume")
    try run("create", "-size", "4m", "-fs", "HFS+", "-volname", "idk", image.path)
    try run("attach", "-nobrowse", "-mountpoint", volume.path, image.path)
    defer { try? run("detach", "-force", volume.path) }

    let toVolume = FileInbox(incoming: incoming, downloads: volume, freeSpace: { _ in 200_000_000 })
    let url = try await save("a.txt", "a", in: toVolume)
    #expect(try String(contentsOf: url, encoding: .utf8) == "a" && url.path.hasPrefix(volume.path))
    #expect(try await save("a.txt", "b", in: toVolume).lastPathComponent == "a 2.txt")
    #expect(try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)

    let onVolume = FileInbox(incoming: volume.appending(path: "Incoming"), downloads: downloads, freeSpace: { _ in 200_000_000 })
    let big = try await onVolume.begin(name: "big", size: 8_000_000)
    await #expect(throws: InboxError.diskFull) { for _ in 0..<8 { try await big.write(ByteBuffer(repeating: 1, count: 1_000_000)) } }
    await big.discard()
    #expect(names(volume.appending(path: "Incoming")).isEmpty)

    // On a busy Mac, the room is there only a moment later.
    try await eventually("room again") { ((try? FileManager.default.attributesOfFileSystem(forPath: volume.path)[.systemFreeSize]) as? Int ?? 0) > 1_000_000 }

    // Fits here, but not there.
    let late = try await toVolume.begin(name: "late", size: nil)
    for _ in 0..<8 { try await late.write(ByteBuffer(repeating: 1, count: 1_000_000)) }
    await #expect(throws: InboxError.diskFull) { try await late.finish(modified: nil) }
    #expect(names(volume).filter { !$0.hasPrefix(".f") && !$0.hasPrefix(".T") }.sorted() == ["Incoming", "a 2.txt", "a.txt"] && names(incoming).isEmpty)
  }
}
