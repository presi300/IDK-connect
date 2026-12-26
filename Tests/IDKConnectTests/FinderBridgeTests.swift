import FileProvider
import FinderBridge
import Foundation
import KDEConnectKit
import Synchronization
import Testing
@testable import IDKConnect

/// Plays a device's files.
private final class FakeFiles: FinderSource {
  let asked = Mutex<[String]>([])
  let problem = Mutex<(any Error)?>(nil), folders = Mutex<[String]>([]), isCancelled = Mutex(false)
  static let photo = CatalogItem(id: "7", parent: "root", name: "é / photo.jpg", kind: .file, size: 1 << 40, modified: .max)
  static let folder = CatalogItem(id: "8", parent: "7", name: "DCIM", kind: .folder, size: 0, modified: 0, rights: .all)

  let refusal = Mutex<ChangeProblem?>(nil)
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
  func create(_ new: NewItem, from file: FileHandle?) async throws -> CatalogItem? {
    try check()
    if let refusal = refusal.withLock({ $0 }) { throw refusal }
    asked.withLock { $0.append("create \(new.name) in \(new.parent) \(new.isFolder) \(new.modified) \(new.mayExist)") }
    if new.name == "nothing" { return nil }
    if new.name == "slow" {
      do { try await Task.sleep(for: .seconds(30)) } catch {
        isCancelled.withLock { $0 = true }
        throw error
      }
    }
    if let file { try read(file) }
    return Self.folder
  }
  func change(_ id: String, _ change: ItemChange, from file: FileHandle?) async throws -> (item: CatalogItem, mustFetch: Bool) {
    try check()
    if let refusal = refusal.withLock({ $0 }) { throw refusal }
    asked.withLock { $0.append("change \(id) \(change.base?.text ?? "-") \(change.name ?? "-") \(change.parent ?? "-") \(change.modified) \(change.itemName ?? "-") \(change.itemParent ?? "-")") }
    if let file { try read(file) }
    return (Self.photo, true)
  }
  func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws {
    try check()
    if let refusal = refusal.withLock({ $0 }) { throw refusal }
    asked.withLock { $0.append("remove \(id) \(base?.text ?? "-") \(withContents)") }
  }
  /// Its first 5 bytes.
  private func read(_ file: FileHandle) throws { let data = try file.read(upToCount: 5) ?? Data(); asked.withLock { $0.append(String(decoding: data, as: UTF8.self)) } }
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
    return item.id == other.id && item.parent == other.parent && item.name == other.name && item.isFolder == (other.kind == .folder) && item.rights == other.rights.rawValue && item.size == Int64(other.size) && item.modified == Int64(other.modified)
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
    app.cancel("t")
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

  private func file(_ text: String) throws -> FileHandle {
    let url = FileManager.default.temporaryDirectory.appending(path: "idkconnect-tests-\(UUID().uuidString)")
    try Data(text.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try FileHandle(forReadingFrom: url)
  }

  @Test func newItemsComeThroughWhole() async throws {
    let new = BridgeItem(id: "", parent: "7", name: "a", isFolder: false, size: 0, modified: 12), file = try file("contents")
    let item: BridgeItem? = try await line.ask { app, reply in app.create(new, mayExist: true, token: "t", from: file) { item, _ in reply(item) } }
    #expect(same(item, FakeFiles.folder) && line.files.asked.withLock { $0 } == ["create a in 7 false 12 true", "conte"])
    // How far the app has read is seen here, too.
    #expect(try file.offset() == 5)
    let folder = BridgeItem(id: "", parent: "root", name: "nothing", isFolder: true, size: 0, modified: -5)
    let nothing: (BridgeItem?, NSError?) = try await line.ask { app, reply in app.create(folder, mayExist: false, token: "t", from: nil) { reply(($0, $1)) } }
    #expect(nothing.0 == nil && nothing.1 == nil && line.files.asked.withLock { $0.last } == "create nothing in root true 0 false")
  }

  @Test func changesToItemsComeThroughWhole() async throws {
    let file = try file("contents")
    let all: (BridgeItem?, Bool) = try await line.ask { app, reply in
      app.change("7", BridgeChange(base: "5 6", name: "b", parent: "8", modified: 1 << 40, itemName: "b", itemParent: "8"), token: "t", from: file) { item, mustFetch, _ in reply((item, mustFetch)) }
    }
    #expect(same(all.0, FakeFiles.photo) && all.1)
    let _: Bool = try await line.ask { app, reply in app.change("7", BridgeChange(base: "folder", name: nil, parent: nil, modified: 0, itemName: "n", itemParent: "root"), token: "t", from: nil) { _, _, _ in reply(true) } }
    let _: Bool = try await line.ask { app, reply in app.remove("7", base: "5 6", withContents: false) { _, _ in reply(true) } }
    let _: Bool = try await line.ask { app, reply in app.remove("8", base: nil, withContents: true) { _, _ in reply(true) } }
    #expect(line.files.asked.withLock { $0 } == ["change 7 5 6 b 8 \(UInt32.max) b 8", "conte", "change 7 - - - 0 n root", "remove 7 5 6 false", "remove 8 - true"])
  }

  @Test func sendingCanBeCancelled() async throws {
    let app = line.connection.remoteObjectProxy as! any FinderQuestions, error = Mutex2()
    app.create(BridgeItem(id: "", parent: "7", name: "slow", isFolder: false, size: 0, modified: 0), mayExist: false, token: "t", from: try file("a")) { _, problem in error.value.withLock { $0 = problem } }
    app.cancel("t")
    try await eventually("cancelled") { error.value.withLock { $0 } != nil }
    #expect(error.value.withLock { $0?.code } == NSUserCancelledError && line.files.isCancelled.withLock { $0 })
  }

  private static let refusals: [(ChangeProblem, NSFileProviderError.Code, id: String?)] = [
    (.taken(FakeFiles.photo), .filenameCollision, "7"), (.changedMeanwhile, .deletionRejected, "7"), (.nameNotPossible, .cannotSynchronize, nil), (.otherStorage, .cannotSynchronize, nil), (.notAllowed, .cannotSynchronize, nil),
    (.notSent, .serverUnreachable, nil), (.full, .insufficientQuota, nil), (.notEmpty, .directoryNotEmpty, nil), (.gone("7"), .noSuchItem, nil), (.parentGone("8"), .noSuchItem, nil),
  ]
  @Test(arguments: 0..<10) func finderUnderstandsWhyNot(_ index: Int) async throws {
    let (problem, code, id) = Self.refusals[index]
    let new = BridgeItem(id: "", parent: "7", name: "a", isFolder: false, size: 0, modified: 12)
    line.files.refusal.withLock { $0 = problem }
    let created: (BridgeItem?, NSError?) = try await line.ask { app, reply in app.create(new, mayExist: false, token: "t", from: nil) { reply(($0, $1)) } }
    let changed: (BridgeItem?, NSError?) = try await line.ask { app, reply in app.change("7", BridgeChange(base: nil, name: "a", parent: nil, modified: 0, itemName: "a", itemParent: "root"), token: "t", from: nil) { reply(($0, $2)) } }
    let removed: (BridgeItem?, NSError?) = try await line.ask { app, reply in app.remove("7", base: nil, withContents: false) { reply(($0, $1)) } }
    // A refused deletion must bring the item back in Finder. With `.cannotSynchronize`, macOS would try it again later.
    let isRejected = [.changedMeanwhile, .nameNotPossible, .otherStorage, .notAllowed].contains(problem)
    #expect(removed.1?.code == (isRejected ? NSFileProviderError.deletionRejected : code).rawValue && removed.0?.id == (isRejected ? "7" : id))
    let full: (BridgeItem?, NSError?) = try await line.ask { app, reply in app.remove("7", base: nil, withContents: true) { reply(($0, $1)) } }
    if problem == .notEmpty { #expect(full.1?.code == NSFileProviderError.deletionRejected.rawValue && full.0?.id == "7") }
    for (_, error) in [created, changed] {
      #expect(error?.domain == NSFileProviderErrorDomain && error?.code == code.rawValue)
      // Apple's errors need the item that is in the way, or the ID of the one that is missing.
      if case .gone(let id) = problem { #expect(error?.userInfo[FinderBridge.missing] as? String == id) }
      if case .parentGone(let id) = problem { #expect(error?.userInfo[FinderBridge.missing] as? String == id) }
    }
    if case .taken(let item) = problem { #expect(same(created.0, item) && same(changed.0, item)) }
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
