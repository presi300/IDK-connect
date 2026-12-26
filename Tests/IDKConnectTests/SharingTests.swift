import AppKit
import KDEConnectKit
import SimulatedPhone
import Testing
@testable import IDKConnect

@MainActor struct SharedTests {
  private let test = TestPasteboard()
  private var pasteboard: NSPasteboard { NSPasteboard(name: test.name) }

  private func write(_ objects: [any NSPasteboardWriting], text: String? = nil) {
    pasteboard.clearContents()
    pasteboard.writeObjects(objects)
    if let text { pasteboard.setString(text, forType: .string) }
  }

  @Test func readsWhatIsDropped() {
    pasteboard.clearContents()
    #expect(Shared(pasteboard) == nil)
    write([URL(filePath: "/tmp/a.jpg") as NSURL, URL(filePath: "/tmp/b.jpg") as NSURL], text: "a.jpg")
    #expect(Shared(pasteboard) == .files([URL(filePath: "/tmp/a.jpg"), URL(filePath: "/tmp/b.jpg")]))
    write([URL(string: "https://example.com/a")! as NSURL], text: "Example")
    #expect(Shared(pasteboard) == .link(URL(string: "https://example.com/a")!))
    write([URL(string: "ssh://example.com")! as NSURL])
    #expect(Shared(pasteboard) == .text("ssh://example.com"))
    write([], text: "https://example.com is nice")
    #expect(Shared(pasteboard) == .text("https://example.com is nice"))
    write([], text: " \n")
    #expect(Shared(pasteboard) == nil)
  }
}

struct TransferTextTests {
  private func transfer(_ direction: Transfer.Direction, files: Int = 1, total: Int64? = 120_000_000, _ state: TransferState = .running, finished: Int = 0, bytes: Int64 = 34_000_000) -> Transfer {
    .sample(deviceID: "a", direction: direction, files: files, name: "photo.jpg", total: total, state: state, finished: finished, bytes: bytes)
  }

  @Test func titles() {
    #expect(transferTitle(transfer(.toDevice)) == "Sending photo.jpg")
    #expect(transferTitle(transfer(.fromDevice, files: 5, finished: 1)) == "Receiving 2 of 5: photo.jpg")
    #expect(transferTitle(transfer(.toDevice, .waiting)) == "Waiting to send photo.jpg")
    #expect(transferTitle(transfer(.toDevice, files: 5, .waiting)) == "Waiting to send 5 files")
    #expect(transferTitle(transfer(.toDevice, .done)) == "Sent photo.jpg")
    #expect(transferTitle(transfer(.fromDevice, files: 5, .done, finished: 5)) == "Saved 5 files in Downloads")
    #expect(transferTitle(transfer(.toDevice, .failed(.changed))) == "photo.jpg wasn't sent")
    #expect(transferTitle(transfer(.toDevice, files: 5, .failed(.changed), finished: 2)) == "3 of 5 files weren't sent")
    #expect(transferTitle(transfer(.fromDevice, files: 5, .failed(.notAll), finished: 4)) == "1 of 5 files wasn't received")
  }

  @Test func amounts() {
    #expect(transferAmount(transfer(.toDevice)) == "34 MB of 120 MB")
    #expect(transferAmount(transfer(.fromDevice, total: nil)) == "34 MB")
  }

  @Test func everyReasonIsExplained() {
    let all: [TransferError] = [.notConnected, .notFetched, .connectionLost, .stoppedByPhone, .notAll, .diskFull, .noAccessToDownloads, .cannotSave, .cannotRead, .changed, .isFolder, .noFreePort]
    #expect(Set(all.map(transferProblem)).count == all.count)
    #expect(transferProblem(.isFolder) == "Folders can't be sent. Compress the folder in Finder first.")
    #expect(transferProblem(.noAccessToDownloads) == "IDK Connect isn't allowed to use your Downloads folder.")
  }

  @Test func lineShowsTheRunningTransfer() {
    var device = DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired)
    let running = transfer(.toDevice)
    #expect(LinkLineState(device, transfers: [transfer(.fromDevice, .done), running]) == .transferring(.toDevice, percent: 28))
    #expect(LinkLineState(device, transfers: [transfer(.toDevice, total: nil)]) == .transferring(.toDevice, percent: nil))
    #expect(LinkLineState(device, transfers: [running], isDropping: true) == .dropping)
    device.connection = .disconnected(.notAnswering)
    #expect(LinkLineState(device, transfers: [running], isDropping: true) == .brokenNearPhone)
  }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct SharingTests {
  private let app: AppHarness
  private let phone: SimulatedPhone
  private var model: AppModel { app.model }

  init() throws {
    app = try AppHarness()
    phone = try SimulatedPhone()
  }

  private func file(_ name: String, _ count: Int = 1000) throws -> URL {
    try FileManager.default.createDirectory(at: app.folder, withIntermediateDirectories: true)
    let url = app.folder.appending(path: name)
    try Data(repeating: 3, count: count).write(to: url)
    return url
  }
  private func offered() async throws -> Packet { try await phone.received("kdeconnect.share.request") }
  private func share(_ key: String, _ value: String) async throws { try await phone.send(Packet(type: "kdeconnect.share.request", body: [key: .string(value)])) }

  @Test func theRingIsAboutAllTransfers() {
    func transfer(_ total: Int64?, _ bytes: Int64, _ state: TransferState = .running) -> Transfer { .sample(deviceID: "a", direction: .toDevice, name: "a", total: total, state: state, bytes: bytes) }
    model.show([transfer(100, 50), transfer(300, 50), transfer(nil, 70), transfer(500, 500, .done)])
    #expect(model.fileProgress == 0.25)
    model.show([transfer(nil, 70)])
    #expect(model.fileProgress == nil)
  }

  @Test func sendsFiles() async throws {
    try await app.start(phone)
    await model.share(.files([try file("a.txt")]), to: try app.device)
    try await app.soon("shown") { model.transfers.map(\.state) == [.running] }
    #expect(model.isTransferring)
    #expect(try await phone.fetch(offered()) == [UInt8](repeating: 3, count: 1000))
    try await app.soon("done") { model.transfers.map(\.state) == [.done] }
    #expect(!model.isTransferring)
    try await app.soon("said, since the panel is closed") { app.banners.notices == ["a.txt sent"] }
    model.finishedStay = .milliseconds(50)
    await model.share(.files([try file("b.txt")]), to: try app.device)
    _ = try await phone.fetch(offered())
    try await app.soon("gone") { model.transfers.allSatisfy { $0.name == "a.txt" } }
    await app.stop(phone)
  }

  @Test func saysWhyFilesCanNotBeSent() async throws {
    try await app.start(phone)
    await model.share(.files([app.folder]), to: try app.device)
    #expect(model.result == "The file couldn't be read.")
    await model.share(.files([FileManager.default.temporaryDirectory]), to: try app.device)
    #expect(model.result == "Folders can't be sent. Compress the folder in Finder first." && model.transfers.isEmpty)
    await app.stop(phone)
  }

  /// The phone can leave while the user is still choosing files.
  @Test func saysSoWhenThePhoneIsGone() async throws {
    try await app.start(phone)
    let device = try app.device, file = try file("a.txt")
    await phone.disconnect()
    try await app.soon("gone") { try app.device.connection != .connected }
    model.isPanelOpen = true
    await model.share(.files([file]), to: device)
    let hosted = try await Hosted(PanelView(model: model))
    #expect(hosted.elements.contains { $0.text.contains("Your device isn't connected.") })
    #expect(app.banners.notices.isEmpty)

    // Dropped on the icon, with the panel closed.
    model.isPanelOpen = false
    await model.share(.link(URL(string: "https://example.com")!), to: device)
    await model.share(.text(String(repeating: "a", count: 40_000_000)), to: device)
    #expect(app.banners.notices == ["The link couldn't be sent", "The text is too long to send"])
    #expect(app.banners.noticeTargets == [.panel, .panel])
    try await app.connect(phone)
    await model.share(.link(URL(string: "https://example.com")!), to: try app.device)
    #expect(app.banners.notices.last == "Link sent")
    await app.stop(phone)
  }

  @Test func failuresStay() async throws {
    try await app.start(phone)
    model.finishedStay = .milliseconds(50)
    await model.share(.files([try file("a.txt")]), to: try app.device)
    try await app.soon("failed") { model.transfers.first?.state == .failed(.notFetched) }
    try await app.soon("said") { app.banners.notices == ["a.txt wasn't sent"] && app.banners.noticeTargets == [.panel] }
    _ = try await offered()
    model.isPanelOpen = true
    let transfer = try #require(model.transfers.first)
    await model.retry(transfer)
    _ = try await phone.fetch(offered())
    try await app.soon("gone after it worked") { model.transfers.isEmpty }
    #expect(app.banners.notices.count == 1, "the panel is open")
    await app.stop(phone)
  }

  @Test func cancelledOnesGo() async throws {
    try await app.start(phone)
    await model.share(.files([try file("a.txt")]), to: try app.device)
    try await app.soon("shown") { !model.transfers.isEmpty }
    await model.cancel(model.transfers[0])
    try await app.soon("gone") { model.transfers.isEmpty }
    #expect(app.banners.notices.isEmpty)
    await app.stop(phone)
  }

  @Test func oneBannerPerBatch() async throws {
    try await app.start(phone)
    for name in ["a.txt", "b.txt"] {
      try await phone.send(Packet(type: "kdeconnect.share.request", body: ["filename": .string(name), "numberOfFiles": .int(2)]), payload: [1, 2, 3])
    }
    try await app.soon("saved") { app.banners.notices == ["2 files received"] }
    let files = ["a.txt", "b.txt"].map { app.downloads.appending(path: $0) }
    guard case .files(let named)? = app.banners.noticeTargets[0] else { Issue.record("no files"); return }
    #expect(Set(named.map(\.path)) == Set(files.map(\.path)) && files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    model.open(.files(named))
    #expect(app.opener.files.first?.sorted() == ["a.txt", "b.txt"])
    await app.stop(phone)
  }

  @Test func sharedLinkOpensOnce() async throws {
    try await app.start(phone)
    for link in ["file:///etc/passwd", "ssh://example.com", "javascript:alert(1)", "https://", "not a link"] { try await share("url", link) }
    try await app.soon("only shown") { app.banners.notices.count == 5 }
    #expect(app.opener.links.isEmpty && app.banners.noticeTargets.allSatisfy { $0 == nil })
    try await share("url", "https://example.com/1")
    try await share("url", "https://example.com/2")
    try await app.soon("second only shown") { app.banners.noticeTargets.last == .link(URL(string: "https://example.com/2")!) }
    #expect(app.opener.links == ["https://example.com/1"])
    model.open(.link(URL(string: "https://example.com/2")!))
    #expect(app.opener.links.count == 2)
    model.open(.link(URL(string: "file:///etc/passwd")!))
    #expect(app.opener.links.count == 2, "whatever a banner says")
    await app.stop(phone)
  }

  @Test(arguments: [true, false]) func sharedTextIsCopied(sync: Bool) async throws {
    var settings = DeviceSettings()
    settings.clipboard = sync
    try await app.start(phone, settings: settings)
    // Copied before the exchange has begun, it wouldn't count.
    if sync { try await app.soon("watching") { app.pasteboard.looks > 1 } }
    app.pasteboard.copy("before")
    if sync { _ = try await phone.received("kdeconnect.clipboard") }
    try await share("text", "Hello")
    try await app.soon("copied") { app.pasteboard.text == "Hello" && app.banners.notices == ["Text copied from Test Phone"] }
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.clipboard", within: .milliseconds(900)) }
    await app.stop(phone)
  }

  @Test func sendsLinksAndText() async throws {
    try await app.start(phone)
    await model.share(.link(URL(string: "https://example.com")!), to: try app.device)
    #expect(try await offered().body == ["url": .string("https://example.com")] && model.result == "Link sent")
    await model.share(.text("Hi"), to: try app.device)
    #expect(try await offered().body == ["text": .string("Hi")] && model.result == "Text sent")
    let device = try app.device
    await phone.disconnect()
    try await app.soon("gone") { try app.device.connection != .connected }
    await model.share(.text("Hi"), to: device)
    #expect(model.result == "The text couldn't be sent")
    #expect(!model.canShare)
    await app.stop(phone)
  }
}
