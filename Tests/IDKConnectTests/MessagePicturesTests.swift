import AppKit
import ImageIO
import KDEConnectKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import IDKConnect

private func picture(_ type: UTType, width: Int = 40, height: Int = 20) throws -> [UInt8] {
  let isGray = type != .heic
  let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: isGray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: isGray ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(gray: 0.5, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
  let data = NSMutableData()
  let to = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(to, try #require(context.makeImage()), nil)
  try #require(CGImageDestinationFinalize(to))
  return Array(data as Data)
}
private func message(_ files: [(String, String)], time: Int64 = 1_700_000_000_123) -> TextMessage {
  TextMessage.all(in: Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .array([.object([
    "_id": .int(1), "thread_id": .int(7), "date": .int(time), "type": .int(1), "body": .string(""), "addresses": .array([.object(["address": .string("+359888123456")])]),
    "attachments": .array(files.enumerated().map { .object(["part_id": .int(Int64($0 + 1)), "mime_type": .string($1.1), "unique_identifier": .string($1.0)]) })])])]))[0]
}

@Suite struct MessagePicturesTests {
  @Test(arguments: [UTType.jpeg, .png, .gif, .heic]) func commonKinds(type: UTType) throws {
    let image = try #require(MessagePictures.image(try picture(type), longestSide: 100))
    #expect(image.size == NSSize(width: 40, height: 20))
  }
  @Test func webP() throws {
    let bytes = Array(try #require(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA")))
    #expect(MessagePictures.image(bytes, longestSide: 100) != nil)
  }
  /// What it is counts, not what the device calls it.
  @Test func nothingElse() throws {
    #expect(MessagePictures.image(try picture(.tiff), longestSide: 100) == nil)
    #expect(MessagePictures.image(Array("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), longestSide: 100) == nil)
    #expect(MessagePictures.image(Array("%PDF-1.4".utf8), longestSide: 100) == nil)
    #expect(MessagePictures.image([], longestSide: 100) == nil)
    #expect(MessagePictures.image(Array(try picture(.jpeg).prefix(30)), longestSide: 100) == nil)
  }
  @Test func scaledDown() throws {
    let image = try #require(MessagePictures.image(try picture(.jpeg, width: 20_000, height: 20_000), longestSide: 500))
    #expect(image.size == NSSize(width: 500, height: 500))
  }
  @Test func names() throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000), zone = try #require(TimeZone(identifier: "UTC"))
    func name(_ kind: String) -> String { MessagePictures.fileName(kind: kind, date: date, zone: zone) }
    #expect(name("image/jpeg") == "Picture 2023-11-14 at 22.13.jpg")
    #expect(name("image/jpg") == "Picture 2023-11-14 at 22.13.jpg")
    #expect(name("image/png") == "Picture 2023-11-14 at 22.13.png")
    #expect(name("video/mp4") == "Video 2023-11-14 at 22.13.mp4")
    #expect(name("application/pdf") == "File 2023-11-14 at 22.13.pdf")
    #expect(name("something/../../else") == "File 2023-11-14 at 22.13")
    #expect(name("") == "File 2023-11-14 at 22.13")
  }
}

private final class Box<Value: Sendable>: Sendable {
  private let value: Mutex<Value>
  init(_ value: Value) { self.value = Mutex(value) }
  func withLock<Result: Sendable>(_ act: @Sendable (inout sending Value) throws -> sending Result) rethrows -> Result { try value.withLock(act) }
}

@MainActor @Suite struct MessageFilesTests {
  private let model = MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in }
  private let answers = Box<[String: Result<[UInt8], any Error>]>([:]), asked = Box<[String]>([])

  private func connect(after pause: Duration = .zero) {
    model.connected(MessagesLine(page: { _, _ in [] }, file: { [answers, asked] file in
      asked.withLock { $0.append(file.name) }
      try await Task.sleep(for: pause)
      return try answers.withLock { $0[file.name] ?? .failure(MessagesError.silent) }.get()
    }, askAgain: {}))
  }
  private func state(_ message: TextMessage, _ index: Int = 0) -> MessagesModel.FileState? { model.fileState(message.files[index], of: message) }

  @Test func seeingAndSaving() async throws {
    let message = message([("P", "image/png")]), bytes = try picture(.png)
    answers.withLock { $0["P"] = .success(bytes) }
    let saved = Box<[(bytes: [UInt8], name: String, date: Date)]>([])
    model.saveFile = { [saved] bytes, name, date in
      saved.withLock { $0.append((bytes, name, date)) }
      return URL(filePath: "/x/\(name)")
    }
    connect()
    await model.view(message.files[0], of: message)
    #expect(model.viewed?.image?.size == NSSize(width: 40, height: 20) && state(message) == nil)
    #expect(saved.withLock { $0.isEmpty }, "nothing is kept without Save")
    await model.save(message.files[0], of: message)
    #expect(asked.withLock { $0 } == ["P"], "it was here already")
    #expect(saved.withLock { $0.count == 1 && $0[0].bytes == bytes && $0[0].name.hasPrefix("Picture 2023-11-1") && $0[0].name.hasSuffix(".png") && $0[0].date == message.date })
    guard case .saved = state(message) else { Issue.record("\(String(describing: state(message)))"); return }
    model.closeViewer()
    #expect(model.viewed == nil)
  }

  @Test(arguments: [(MessagesError.silent as any Error, "Phone didn't send it."), (PayloadError.tooLarge, "It's larger than 25 MB."), (MessagesError.notConnected, "Phone isn't connected."),
                    (PayloadError.timedOut, "It didn't arrive completely.")])
  func problems(error: any Error, line: String) async throws {
    let message = message([("P", "image/png")])
    answers.withLock { $0["P"] = .failure(error) }
    connect()
    await model.save(message.files[0], of: message)
    #expect(state(message) == .failed(line))
  }

  @Test func problemsWithSaving() async throws {
    let message = message([("P", "image/png")])
    answers.withLock { $0["P"] = .success([1]) }
    model.saveFile = { _, _, _ in throw TransferError.diskFull }
    connect()
    await model.save(message.files[0], of: message)
    #expect(state(message) == .failed("There isn't enough space on this Mac."))
    // It isn't a picture.
    await model.view(message.files[0], of: message)
    #expect(model.viewed?.image == nil && state(message) == .failed("This picture can't be shown here. You can save it."))
  }

  @Test func withoutAConnection() async {
    let message = message([("P", "image/png")])
    await model.save(message.files[0], of: message)
    #expect(state(message) == .failed("Phone isn't connected."))
  }

  /// The slow one must not take the place of the one opened after it, and is asked for only once.
  @Test func severalAtOnce() async throws {
    let message = message([("P", "image/png"), ("Q", "image/png")]), small = try picture(.png), large = try picture(.png, width: 80)
    answers.withLock { $0 = ["P": .success(small), "Q": .success(large)] }
    model.saveFile = { _, name, _ in URL(filePath: "/x/\(name)") }
    connect(after: .milliseconds(100))
    let first = Task { await model.view(message.files[0], of: message) }
    try await Task.sleep(for: .milliseconds(20))
    #expect(state(message) == .loading)
    let save = Task { await model.save(message.files[0], of: message) }, second = Task { await model.view(message.files[1], of: message) }
    await first.value
    await save.value
    await second.value
    #expect(model.viewed?.image?.size.width == 80)
    #expect(asked.withLock { $0.sorted() } == ["P", "Q"])
    guard case .saved = state(message) else { Issue.record("not saved"); return }
    // Another conversation is another matter.
    model.isWritingNew = true
    #expect(model.viewed == nil)
  }

  @Test func contactsPictures() throws {
    let photo = Data(try picture(.jpeg, width: 400, height: 400)).base64EncodedString()
    #expect(model.picture(for: "+359888123456") == nil)
    model.handle(.contacts(["1": try #require(ContactCard("FN:Ann Example\r\nTEL:0888123456\r\nPHOTO;ENCODING=BASE64;JPEG:\(photo)\r\n\r\n"))]))
    #expect(model.picture(for: "+359888123456")?.size == NSSize(width: 64, height: 64))
    #expect(model.picture(for: "+359888000000") == nil)
    #expect(MessageText.initials("Ann Example") == "AE" && MessageText.initials("Ann Maria Example") == "AE" && MessageText.initials("élan") == "É")
    #expect(MessageText.initials("+359888") == nil && MessageText.initials("") == nil)
  }
}
