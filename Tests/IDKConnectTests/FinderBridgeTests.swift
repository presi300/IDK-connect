import FileProvider
import FinderBridge
import Foundation
import KDEConnectKit
import Synchronization
import Testing
@testable import IDKConnect

/// Plays a device's files.
private final class FakeFiles: FinderSource {
  let problem = Mutex<(any Error)?>(nil), folders = Mutex<[String]>([]), isCancelled = Mutex(false)
  static let photo = CatalogItem(id: "7", parent: "root", name: "é / photo.jpg", kind: .file, size: 1 << 40, modified: .max)
  static let folder = CatalogItem(id: "8", parent: "7", name: "DCIM", kind: .folder, size: 0, modified: 0)

  private func check() throws { if let problem = problem.withLock({ $0 }) { throw problem } }
  func item(_ id: String) async throws -> CatalogItem {
    try check()
    return id == "7" ? Self.photo : Self.folder
  }
  func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?) {
    try check()
    return after == nil ? ([Self.photo, Self.folder], "8") : ([], nil)
  }
  func all(after: String?) async throws -> (items: [CatalogItem], next: String?) { after == nil ? ([Self.folder], "8") : ([Self.photo], nil) }
  func now() async throws -> Int64 { 1 << 41 }
  func changes(since anchor: Int64) async throws -> (changes: Changes, now: Int64, isMore: Bool)? {
    try check()
    if anchor == 0 { return nil }
    var changes = Changes()
    (changes.changed, changes.removed) = ([Self.folder], ["1", "2"])
    return (changes, 99, true)
  }
  func download(_ id: String, into file: FileHandle) async throws -> CatalogItem {
    try check()
    if id == "slow" {
      do { try await Task.sleep(for: .seconds(30)) } catch {
        isCancelled.withLock { $0 = true }
        throw error
      }
    }
    try file.write(contentsOf: Data("contents".utf8))
    return Self.photo
  }
  func folderOpened(_ id: String) async { folders.withLock { $0.append("+" + id) } }
  func folderClosed(_ id: String) async { folders.withLock { $0.append("-" + id) } }
}

/// The two sides, connected as in reality, but inside the test.
private final class Line: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
  let files = FakeFiles(), listener = NSXPCListener.anonymous(), connection: NSXPCConnection
  override init() {
    connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    super.init()
    listener.delegate = self
    listener.resume()
    connection.remoteObjectInterface = FinderBridge.questions()
    connection.resume()
  }
  deinit {
    connection.invalidate()
    listener.invalidate()
  }
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = FinderBridge.questions()
    connection.exportedObject = FinderAnswers(files)
    connection.resume()
    return true
  }
  func ask<T: Sendable>(_ question: (any FinderQuestions, @escaping @Sendable (T) -> Void) -> Void) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      let app = connection.remoteObjectProxyWithErrorHandler { continuation.resume(throwing: $0) } as! any FinderQuestions
      question(app) { continuation.resume(returning: $0) }
    }
  }
}

struct FinderBridgeTests {
  private func eventually(_ what: Comment, _ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition(), what)
  }
  private let line = Line()
  private func same(_ item: BridgeItem?, _ other: CatalogItem) -> Bool {
    guard let item else { return false }
    return item.id == other.id && item.parent == other.parent && item.name == other.name && item.isFolder == (other.kind == .folder) && item.size == Int64(other.size) && item.modified == Int64(other.modified)
  }

  @Test func itemsComeThroughWhole() async throws {
    let item: BridgeItem? = try await line.ask { app, reply in app.item("7") { item, _ in reply(item) } }
    #expect(same(item, FakeFiles.photo))
  }

  @Test func foldersComeInPages() async throws {
    let first: ([BridgeItem], String?) = try await line.ask { app, reply in app.children("root", after: nil) { items, next, _ in reply((items, next)) } }
    #expect(first.0.count == 2 && same(first.0[0], FakeFiles.photo) && same(first.0[1], FakeFiles.folder) && first.1 == "8")
    let second: ([BridgeItem], String?) = try await line.ask { app, reply in app.children("root", after: "8") { items, next, _ in reply((items, next)) } }
    #expect(second.0.isEmpty && second.1 == nil)
  }

  @Test func everythingThatIsKnownComesInPages() async throws {
    let line = Line()
    let first: ([BridgeItem], String?, NSError?) = try await line.ask { app, reply in app.children(FinderBridge.everything, after: nil) { reply(($0, $1, $2)) } }
    #expect(first.0.map(\.id) == ["8"] && first.1 == "8" && first.2 == nil)
    let second: ([BridgeItem], String?, NSError?) = try await line.ask { app, reply in app.children(FinderBridge.everything, after: "8") { reply(($0, $1, $2)) } }
    #expect(second.0.map(\.id) == ["7"] && second.1 == nil)
  }

  /// macOS may not get two answers to one question.
  @Test func onlyTheFirstAnswerCounts() {
    let once = Once(), count = Mutex(0)
    for _ in 0..<3 { once.run { count.withLock { $0 += 1 } } }
    #expect(count.withLock { $0 } == 1)
  }

  @Test func changesComeThroughWhole() async throws {
    #expect(try await line.ask { (app, reply: @escaping @Sendable (Int64) -> Void) in app.now { now, _ in reply(now) } } == 1 << 41)
    let changes: BridgeChanges? = try await line.ask { app, reply in app.changes(since: 5) { changes, _ in reply(changes) } }
    #expect(same(changes?.changed.first, FakeFiles.folder) && changes?.removed == ["1", "2"] && changes?.now == 99 && changes?.isMore == true && changes?.startsAgain == false)
    let old: BridgeChanges? = try await line.ask { app, reply in app.changes(since: 0) { changes, _ in reply(changes) } }
    #expect(old?.startsAgain == true)
  }

  @Test func theAppFillsTheFile() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "idkconnect-tests-\(UUID().uuidString)")
    #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try FileHandle(forUpdating: url)
    let item: BridgeItem? = try await line.ask { app, reply in app.download("7", token: "t", into: file) { item, _ in reply(item) } }
    #expect(same(item, FakeFiles.photo))
    #expect(try String(contentsOf: url, encoding: .utf8) == "contents")
  }

  @Test func aDownloadCanBeCancelled() async throws {
    let file = try #require(FileHandle(forUpdatingAtPath: "/dev/null"))
    let app = line.connection.remoteObjectProxy as! any FinderQuestions, error = Mutex2()
    app.download("slow", token: "t", into: file) { _, problem in error.value.withLock { $0 = problem } }
    app.cancelDownload("t")
    try await eventually("cancelled") { error.value.withLock { $0 } != nil }
    #expect(error.value.withLock { $0?.domain == NSCocoaErrorDomain && $0?.code == NSUserCancelledError })
  }
  private final class Mutex2: Sendable { let value = Mutex<NSError?>(nil) }

  @Test func openAndClosedReachTheFilesInOrder() async throws {
    let app = line.connection.remoteObjectProxy as! any FinderQuestions
    for _ in 0..<20 {
      app.opened("7")
      app.closed("7")
    }
    try await eventually("all") { line.files.folders.withLock { $0.count } == 40 }
    #expect(line.files.folders.withLock { $0 } == Array(repeating: ["+7", "-7"], count: 20).flatMap(\.self))
  }

  private static let problems: [(any Error & Sendable, String, Int)] = [
    (FilesProblem.notConnected, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue), (FilesProblem.unreachable, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue),
    (FilesProblem.lost, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue), (FilesProblem.timedOut, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue),
    (FilesProblem.loginFailed, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue), (FilesProblem.keepsChanging, NSFileProviderErrorDomain, NSFileProviderError.serverUnreachable.rawValue),
    (FilesProblem.refused("No permission"), NSFileProviderErrorDomain, NSFileProviderError.notAuthenticated.rawValue), (FilesProblem.wrongKey, NSFileProviderErrorDomain, NSFileProviderError.notAuthenticated.rawValue),
    (SFTPError.noSuchFile, NSFileProviderErrorDomain, NSFileProviderError.noSuchItem.rawValue), (SFTPError.noPermission, NSCocoaErrorDomain, NSFileReadNoPermissionError),
    (POSIXError(.ENOSPC), NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
  ]
  @Test(arguments: 0..<11) func finderUnderstandsTheProblem(_ index: Int) async throws {
    let (problem, domain, code) = Self.problems[index]
    line.files.problem.withLock { $0 = problem }
    let error: NSError? = try await line.ask { app, reply in app.item("7") { _, error in reply(error) } }
    #expect(error?.domain == domain && error?.code == code)
  }
}
