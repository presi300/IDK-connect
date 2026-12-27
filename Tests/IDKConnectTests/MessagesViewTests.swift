import AppKit
import KDEConnectKit
import SwiftUI
import Testing
@testable import IDKConnect

private func text(_ id: Int64, in conversation: Int64 = 7, at time: Int64, type: Int64 = 1, unread: Bool = false, from addresses: [String] = ["+359888123456"], _ text: String, picture: Bool = false, preview: Data? = nil) -> TextMessage {
  var item: [String: JSONValue] = [
    "_id": .int(id), "thread_id": .int(conversation), "date": .int(time), "type": .int(type), "read": .int(unread ? 0 : 1), "body": .string(text),
    "addresses": .array(addresses.map { .object(["address": .string($0)]) })]
  if picture {
    var file: [String: JSONValue] = ["part_id": .int(1), "mime_type": .string("image/jpeg"), "unique_identifier": .string("P")]
    if let preview { file["encoded_thumbnail"] = .string(preview.base64EncodedString()) }
    item["attachments"] = .array([.object(file)])
  }
  return TextMessage.all(in: Packet(type: "kdeconnect.sms.messages", body: ["version": .int(2), "messages": .array([.object(item)])]))[0]
}

/// One at a time: focus belongs to the whole app.
@MainActor @Suite(.serialized) struct MessagesViewTests {
  @Test func timesInTheList() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let now = Date(timeIntervalSince1970: 1_700_000_000)  // Tuesday, 14 November 2023, 22:13
    func short(_ ago: Double) -> String { MessageText.short(now.addingTimeInterval(-ago), now: now, calendar: calendar, locale: Locale(identifier: "en_GB")) }
    #expect(short(60) == "22:12")
    #expect(short(86_400) == "Mon")
    #expect(short(6 * 86_400) == "Wed")
    #expect(short(7 * 86_400) == "7 Nov")
    #expect(short(400 * 86_400) == "10/10/2022")
  }

  @Test func onlyWebAddressesAreLinks() {
    func links(_ text: String) -> [String] { MessageText.linked(text).runs.compactMap { $0.link?.absoluteString } }
    #expect(links("See https://example.com/a?b=1, ok") == ["https://example.com/a?b=1"])
    #expect(links("ann@example.com or tel:123 or file:///etc/passwd or +359888123456") == [])
    #expect(links("Hello") == [])
    let whole = "go to http://a.example/x now"
    #expect(String(MessageText.linked(whole).characters) == whole)
  }

  @Test func rows() {
    let base: Int64 = 1_700_000_000_123, two = ["+1", "+2"]
    let all = [text(1, at: base, from: two, "a"), text(2, at: base + 1000, from: two, "b"), text(3, at: base + 2000, from: ["+2", "+1"], "c"),
               text(4, at: base + 3000, type: 2, from: two, "d"), text(5, at: base + 4000, from: ["+2", "+1"], "e"), text(6, at: base + 4_000_000, from: ["+2", "+1"], "f")]
    func look(_ isGroup: Bool) -> [String] {
      MessageRow.all(all, [], isGroup: isGroup) { "n" + $0 }.map { row in
        switch row {
        case .time: "time"
        case .message(let message, let sender): message.text + (sender.map { " " + $0 } ?? "")
        case .outgoing: "out"
        }
      }
    }
    #expect(look(true) == ["time", "a n+1", "b", "c n+2", "d", "e n+2", "time", "f n+2"])
    #expect(look(false) == ["time", "a", "b", "c", "d", "e", "time", "f"])
  }

  @Test func wordsInTheList() {
    #expect(MessageText.preview(text(1, at: 1, "Hi\n there")) == "Hi there")
    #expect(MessageText.preview(text(1, at: 1, type: 2, "Hi")) == "You: Hi")
    #expect(MessageText.preview(text(1, at: 1, "", picture: true)) == "Picture")
    #expect(MessageText.preview(nil) == "")
    #expect(MessageText.label(title: "Ann", text: "Hi", time: "12:40", isUnread: true, hasProblem: true) == "unread, Ann, a message wasn't sent or confirmed, Hi, 12:40")
  }

  /// In a window that is never shown. The keys go to it alone, not to this Mac.
  @Test func keysAndScrolling() async throws {
    let base: Int64 = 1_700_000_000_123, all = (0..<150).map { text($0, at: base + $0 * 1000, "Message number \($0)") }
    let model = MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in }
    model.connected(MessagesLine(page: { _, before in Array(all.filter { $0.id.time <= before ?? .max }.suffix(50)) }, file: { _ in [] }, askAgain: {}))
    model.handle(.messages([all.last!]))
    model.select(.conversation(7), toWrite: true)
    let window = MessagesWindow(model: model).window
    let content = try #require(window.contentView)
    func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) } }
    func soon(_ what: Comment, _ condition: () -> Bool) async throws {
      for _ in 0..<1000 { content.layoutSubtreeIfNeeded(); if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
      try #require(Bool(false), what)
    }
    func scroll() -> NSScrollView? { views(NSScrollView.self, in: content).max { $0.contentView.bounds.width < $1.contentView.bounds.width } }
    try await soon("loaded") { (scroll()?.documentView?.frame.height ?? 0) > 1000 }
    try await Task.sleep(for: .milliseconds(300))
    func fromTheEnd() -> CGFloat { guard let scroll = scroll(), let document = scroll.documentView else { return -1 }; return document.frame.height - scroll.contentView.bounds.maxY }
    #expect(abs(fromTheEnd()) < 60, "\(fromTheEnd())")
    #expect(model.store.conversation(7)?.messages.count == 50)

    func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    var field: NSTextView? { window.firstResponder as? NSTextView }
    // The window isn't in front, so SwiftUI may not put the cursor there by itself.
    try await soon("the field") {
      if field == nil, let text = views(NSTextField.self, in: content).last(where: \.isEditable) { window.makeFirstResponder(text) }
      return field != nil
    }
    field?.insertText("Hi", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await soon("typed") { model.drafts[.conversation(7)] == "Hi" }
    window.sendEvent(try press("\r", 36, .option))
    try await soon("a new line") { model.drafts[.conversation(7)]?.hasPrefix("Hi\n") == true }
    field?.insertText("there", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await soon("typed") { model.drafts[.conversation(7)] == "Hi\nthere" }
    window.sendEvent(try press("\r", 36))
    try await soon("sent") { model.store.outgoing.map(\.text) == ["Hi\nthere"] }
    try await soon("cleared") { field?.string == "" }
    #expect(model.drafts.isEmpty)
    #expect(window.performKeyEquivalent(with: try press("f", 3, .command)), "Find")
    #expect(window.performKeyEquivalent(with: try press("n", 45, .command)), "New message")
    #expect(model.isWritingNew)
    model.select(.conversation(7))
    try await soon("back") { (scroll()?.documentView?.frame.height ?? 0) > 1000 }
    try await Task.sleep(for: .milliseconds(300))

    // New ones show at once if the user is at the end.
    func arrive(_ id: Int64) async throws {
      model.handle(.messages([text(id, at: base + id * 1000, "New\nand\ntall")]))
      try await Task.sleep(for: .milliseconds(200))
      content.layoutSubtreeIfNeeded()
    }
    for id in 200...203 as ClosedRange<Int64> { try await arrive(id) }
    // Several at once.
    for id in 300...305 as ClosedRange<Int64> {
      model.handle(.messages([text(id, at: base + 203_000 + id, "New\nand\ntall")]))
      try await Task.sleep(for: .milliseconds(5))
    }
    try await soon("at the end") { abs(fromTheEnd()) < 60 }
    #expect(abs(fromTheEnd()) < 60, "\(fromTheEnd())")
    let place = try #require(scroll()).contentView
    place.scroll(to: NSPoint(x: 0, y: place.bounds.minY - 400))
    try #require(scroll()).reflectScrolledClipView(place)
    try await Task.sleep(for: .milliseconds(100))
    let before = place.bounds.minY
    try await arrive(204)
    #expect(abs(place.bounds.minY - before) < 5, "\(before) to \(place.bounds.minY)")

    // Older ones come in above, and what was at the top stays there.
    let view = try #require(scroll())
    view.contentView.scroll(to: .zero)
    view.reflectScrolledClipView(view.contentView)
    try await soon("older ones") { (model.store.conversation(7)?.messages.count ?? 0) >= 110 }
    try await Task.sleep(for: .milliseconds(400))
    content.layoutSubtreeIfNeeded()
    #expect(view.contentView.bounds.minY > 500, "\(view.contentView.bounds.minY) of \(view.documentView?.frame.height ?? 0)")
    #expect(model.store.conversation(7)?.messages.count == 110)
  }

  /// What the user types must stay where they type it, whatever arrives.
  @Test func nothingTakesTheCursorAway() async throws {
    let base: Int64 = 1_700_000_000_123, page = [text(1, at: base, "Hello")]
    let model = MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in }
    model.connected(MessagesLine(page: { id, _ in
      try await Task.sleep(for: .milliseconds(300))
      return id == 7 ? page : [text(1, in: 20, at: Packet.currentID(), type: 2, from: ["0888999999"], "Hi")]
    }, file: { _ in [] }, askAgain: {}))
    model.handle(.messages(page))
    let window = MessagesWindow(model: model).window, content = try #require(window.contentView)
    func fields() -> [NSTextField] {
      func all(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(all) }
      return all(content)
    }
    func soon(_ what: Comment, _ condition: () -> Bool) async throws {
      for _ in 0..<1000 { content.layoutSubtreeIfNeeded(); if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
      try #require(Bool(false), what)
    }
    func field(_ hint: String) -> NSTextField? { fields().first { $0.placeholderString == hint || ($0.placeholderAttributedString?.string == hint) } }
    func isTyping(in hint: String) -> Bool { field(hint).map { $0.currentEditor() != nil && window.firstResponder === $0.currentEditor() } ?? false }

    // Into the search, while a conversation is still loading.
    model.select(.conversation(7), toWrite: true)
    try await soon("search") { field("Search") != nil }
    let find = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                             characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
    #expect(window.performKeyEquivalent(with: find))
    try await soon("in the search") { isTyping(in: "Search") }
    try await soon("the cursor stays") { model.wantsCursor == nil }
    try await soon("loaded") { field("Message") != nil }
    try await Task.sleep(for: .milliseconds(200))
    #expect(isTyping(in: "Search"), "\(window.firstResponder as Any) \(fields().map { ($0.placeholderString, $0.currentEditor() != nil) })")

    // On in the same field, when a new conversation gets its place on the device.
    model.startNew(to: "0888999999")
    try await soon("the field") { field("Message") != nil }
    if !isTyping(in: "Message") { window.makeFirstResponder(field("Message")) }
    model.setDraft("Hi", for: .number("0888999999"))
    model.sendDraft(to: .number("0888999999"))
    try await soon("empty") { field("Message")?.stringValue == "" }
    let editor = try #require(field("Message")?.currentEditor())
    editor.insertText("more")
    try await soon("typed") { model.drafts[.number("0888999999")] == "more" }
    model.handle(.messages([text(1, in: 20, at: Packet.currentID(), type: 2, from: ["0888999999"], "Hi")]))
    try await soon("moved") { model.selection == .conversation(20) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(isTyping(in: "Message") && field("Message")?.currentEditor()?.selectedRange == NSRange(location: 4, length: 0))
    field("Message")?.currentEditor()?.insertText("!")
    try await soon("on") { model.drafts == [.conversation(20): "more!"] }

    // To someone else.
    model.isWritingNew = true
    try await soon("to whom") { field("Number") != nil }
    if !isTyping(in: "Number") { window.makeFirstResponder(field("Number")) }
    model.handle(.messages([text(2, in: 20, at: Packet.currentID(), from: ["0888999999"], "Yes?")]))
    try await Task.sleep(for: .milliseconds(200))
    #expect(isTyping(in: "Number"))
  }

  /// A long line in the list's column must not make the content higher than the window, which moves all of it up.
  @Test func theSearchStaysBelowTheTitleBar() async throws {
    let model = MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in }
    model.connected(MessagesLine(page: { _, _ in [] }, file: { _ in [] }, askAgain: {}))
    model.handle(.messages((1...40).map { text(1, in: $0, at: 1_700_000_000_123 + $0, "Hello") }))
    let window = MessagesWindow(model: model).window, content = try #require(window.contentView)
    func search(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(search).first }
    window.setContentSize(window.contentMinSize)
    let none = MessagesEvent.contactsSilent, some = MessagesEvent.contacts([:])
    for (words, event) in [("", some), ("Hello", some), ("nothing like it", some), ("Hello", none), ("nothing like it", none), ("", none), ("", .silent), ("", .stopped), ("nothing like it", .stopped)] {
      model.searchText = words
      model.handle(event)
      for _ in 0..<30 { content.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
      let field = try #require(search(content)), top = field.convert(field.bounds, to: nil).maxY
      #expect(top <= window.contentLayoutRect.maxY, "\"\(words)\", \(model.guide?.line ?? "no hint"): \(top) of \(window.contentLayoutRect.maxY)")
    }
  }

  @Test func aProblemWithAPictureMovesNothing() async throws {
    let model = MessagesModel(deviceID: "a", deviceName: "A device with quite a long name") { _, _, _ in }
    let message = text(1, at: 1_700_000_000_123, "", picture: true)
    model.connected(MessagesLine(page: { _, _ in [message] }, file: { _ in [1] }, askAgain: {}))
    model.handle(.messages([message]))
    let window = MessagesWindow(model: model).window, content = try #require(window.contentView)
    window.setContentSize(window.contentMinSize)
    await model.view(message.files[0], of: message)
    #expect(model.fileState(message.files[0], of: message) == .failed("This picture can't be shown here. You can save it."))
    for _ in 0..<30 { content.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
    func highest(_ view: NSView) -> CGFloat { view.subviews.map(highest).reduce(view is NSSplitView ? view.convert(view.bounds, to: nil).maxY : 0, max) }
    #expect(highest(content) <= content.frame.height, "\(highest(content)) of \(content.frame.height)")
  }

  @Test func choosingAContactWithTheKeys() {
    var choice = NewMessageChoice()
    #expect(choice.pick(of: 0) == nil && choice.pick(of: 1) == 0 && choice.pick(of: 3) == nil, "never a guess")
    choice.move(1, of: 3)
    #expect(choice.pick(of: 3) == 0)
    choice.move(1, of: 3); choice.move(1, of: 3); choice.move(1, of: 3)
    #expect(choice.pick(of: 3) == 2)
    choice.move(-1, of: 3)
    #expect(choice.pick(of: 3) == 1 && choice.pick(of: 1) == 0)
    choice.reset()
    #expect(choice.pick(of: 3) == nil)
  }

  @Test func theWindowIsNeverKept() {
    let window = MessagesWindow(model: MessagesModel(deviceID: "a", deviceName: "Phone") { _, _, _ in })
    #expect(!window.window.isRestorable && window.window.title == "Messages: Phone")
  }
}

private enum MacPicture {
  static func sunset() -> Data? {
    let image = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { area in
      NSGradient(colors: [.systemPurple, .systemOrange])?.draw(in: area, angle: 90)
      NSColor.systemYellow.setFill()
      NSBezierPath(ovalIn: NSRect(x: 110, y: 60, width: 80, height: 80)).fill()
      return true
    }
    return image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .jpeg, properties: [:])
  }
}

/// IDK_PICTURES=<folder> scripts/test --filter MessagesPictures
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["IDK_PICTURES"] != nil)) struct MessagesPictures {
  @Test func draw() async throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["IDK_PICTURES"]!), now = Packet.currentID()
    let photo = try #require(MacPicture.sunset())
    func model() throws -> MessagesModel {
      let model = MessagesModel(deviceID: "a", deviceName: "Nothing Phone 2a") { _, address, _ in if address.hasSuffix("56") { throw ManagerError.notConfirmed } }
      let ann = [
        text(1, at: now - 90_000_123, "Do you want to come over on Saturday? We found the old projector, and Bo has the slides from 2009."),
        text(2, at: now - 89_000_123, type: 2, "Yes! Shall I bring anything?"),
        text(3, at: now - 600_123, "Just yourself. Here's the way: https://example.com/map/12"), text(4, at: now - 500_123, "", picture: true, preview: photo),
        text(5, at: now - 400_123, type: 2, "Looks great, see you then")]
      let bank = [text(1, in: 8, at: now - 30_000_123, unread: true, from: ["Test Bank"], "Your code is 123456. Never tell it to anyone.")]
      let group = [text(1, in: 9, at: (now / 1000 - 200_000) * 1000, from: ["+359888000001", "+359888000002"], "Who brings the cake?"), text(2, in: 9, at: (now / 1000 - 199_900) * 1000, from: ["+359888000002", "+359888000001"], "Me")]
      let others = (0..<12).map { text(1, in: 20 + $0, at: now - 400_000_123 - $0 * 90_000_000, from: ["+35988811000\($0)"], "An older message that is too long to fit into one line of the list") }
      model.connected(MessagesLine(page: { id, _ in id == 7 ? ann : id == 8 ? bank : id == 9 ? group : [] }, file: { _ in Array(photo) }, askAgain: {}))
      model.handle(.messages(ann + bank + group + others))
      model.handle(.contacts(["1": ContactCard("FN:Ann Example\r\nTEL:0888123456")!, "2": ContactCard("FN:Bo Example\r\nTEL:0888000001\r\nPHOTO;ENCODING=BASE64;JPEG:\(photo.base64EncodedString())\r\n\r\n")!, "3": ContactCard("FN:Cleo Example\r\nTEL:0888000002")!]))
      model.select(.conversation(7))
      return model
    }
    let talk = try model(), group = try model(), new = try model(), search = try model(), whole = try model()
    try await Task.sleep(for: .milliseconds(100))
    talk.setDraft("On my way", for: .conversation(7))
    talk.sendDraft(to: .conversation(7))
    talk.setDraft(String(repeating: "This is long. ", count: 14), for: .conversation(7))
    group.select(.conversation(9))
    new.isWritingNew = true
    search.searchText = "nothing like it"
    search.handle(.contactsSilent)
    let sent = try #require(whole.store.conversation(7)?.messages.first { !$0.files.isEmpty })
    await whole.view(sent.files[0], of: sent)
    try await Task.sleep(for: .milliseconds(100))
    for (name, model) in [("talk", talk), ("group", group), ("new", new), ("search", search), ("whole", whole)] {
      for (mode, dark) in [("light", false), ("dark", true)] {
        let content = HStack(spacing: 0) {
          ConversationList(model: model).frame(width: 250)
          Divider()
          if let viewed = model.viewed { PictureView(model: model, viewed: viewed) } else if model.isWritingNew { NewMessageView(model: model) } else { ConversationView(model: model, target: model.selection!) }
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content.frame(width: 760, height: 520).background(Color(nsColor: .windowBackgroundColor))))
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "messages-\(name)-\(mode).png"))
      }
    }
  }
}

/// The window as the website shows it:
///   IDK_WEBSITE=site scripts/test --filter Website
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["IDK_WEBSITE"] != nil)) struct WebsiteMessagesPicture {
  @Test func draw() async throws {
    let now = Packet.currentID(), photo = try #require(MacPicture.sunset()), chosen = Accent.shared.choice
    defer { Accent.shared.choice = chosen; Accent.shared.update() }
    Accent.shared.choice = { .systemPurple }
    Accent.shared.update()
    // From the range kept free for films and books.
    let number = "+447700900123"
    let ann = [
      text(1, at: now - 5_000_123, from: [number], "Do you want to come over on Saturday? We found the old projector."),
      text(2, at: now - 4_900_123, type: 2, from: [number], "Yes! Shall I bring anything?"),
      text(3, at: now - 600_123, from: [number], "Just yourself. This was the view last time:"), text(4, at: now - 590_123, from: [number], "", picture: true, preview: photo),
      text(5, at: now - 400_123, type: 2, from: [number], "Looks great, see you then")]
    let others = [("Bo Example", "Did the parcel arrive?"), ("Cleo Example", "Thanks, that worked"), ("Dentist", "Your appointment is on Tuesday at 14:30."), ("Library", "Two books are due this week."), ("Finn Example", "On the train now")]
      .enumerated().map { text(1, in: 20 + Int64($0.offset), at: now - 9_000_123 - Int64($0.offset) * 70_000_000, unread: $0.offset == 0, from: [$0.element.0], $0.element.1) }
    let model = MessagesModel(deviceID: "a", deviceName: "My phone") { _, _, _ in }
    model.connected(MessagesLine(page: { id, _ in id == 7 ? ann : [] }, file: { _ in Array(photo) }, askAgain: {}))
    model.handle(.messages(ann + others))
    model.handle(.contacts(["1": ContactCard("FN:Ann Example\r\nTEL:07700900123")!]))
    model.select(.conversation(7))
    // Phones get only the conversation: the whole window is too small to read there.
    for (name, dark, narrow) in [("light", false, false), ("dark", true, false), ("phone-light", false, true), ("phone-dark", true, true)] {
      let content = HStack(spacing: 0) {
        if !narrow {
          ConversationList(model: model).frame(width: 250)
          Divider()
        }
        ConversationView(model: model, target: .conversation(7))
      }
      .frame(width: narrow ? 370 : 760, height: 520).background(Color(nsColor: .windowBackgroundColor))
      let window = NSWindow(contentViewController: NSHostingController(rootView: content))
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let view = try #require(window.contentView)
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(900))
      let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: picture)
      try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: ProcessInfo.processInfo.environment["IDK_WEBSITE"]!).appending(path: "messages-\(name).png"))
    }
  }
  /// The website's pictures of the panel and the messages in one, for the README.
  @Test func drawForReadme() throws {
    let site = URL(filePath: ProcessInfo.processInfo.environment["IDK_WEBSITE"]!)
    for (mode, dark) in [("light", false), ("dark", true)] {
      func window(_ name: String, _ width: CGFloat, _ height: CGFloat) throws -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return Image(nsImage: try #require(NSImage(contentsOf: site.appending(path: "\(name)-\(mode).png")))).resizable().frame(width: width, height: height)
          .padding(.top, 8).background(dark ? Color(white: 0.12) : .white).clipShape(shape).padding(7).background(.black, in: RoundedRectangle(cornerRadius: 33, style: .continuous))
      }
      let messages = try window("messages", 660, 452), panel = try window("panel", 300, 583)
      let content = HStack(spacing: 28) {
        messages
        panel
      }
      .frame(width: 1120, height: 690)
      .background(dark ? Color(red: 0x7d / 255, green: 0x3f / 255, blue: 0x6f / 255) : Color(red: 0xc5 / 255, green: 0x81 / 255, blue: 0xb6 / 255), in: RoundedRectangle(cornerRadius: 36, style: .continuous))
      let renderer = ImageRenderer(content: content)
      renderer.scale = 2
      let picture = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
      try #require(picture.representation(using: .png, properties: [:])).write(to: site.appending(path: "../docs/windows-\(mode).png"))
    }
  }
  /// What chat apps and social networks show for a link to the website.
  @Test func drawLinkPreview() throws {
    let field = Color(red: 0xc5 / 255, green: 0x81 / 255, blue: 0xb6 / 255)
    func shape(_ width: CGFloat, _ height: CGFloat, round: CGFloat) -> some View {
      RoundedRectangle(cornerRadius: round, style: .continuous).fill(.white).strokeBorder(.black, lineWidth: 11).frame(width: width, height: height)
    }
    let content = VStack(alignment: .leading, spacing: 0) {
      Text("IDK Connect").font(.system(size: 34, weight: .bold, design: .rounded))
      Text("Your phone and your Mac, actually connected").font(.system(size: 80, weight: .heavy, design: .rounded)).tracking(-1.5).lineSpacing(-6)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
      Spacer(minLength: 0)
      HStack(alignment: .bottom, spacing: 30) {
        VStack(spacing: 12) {
          shape(290, 180, round: 38)
          Capsule().frame(width: 350, height: 24)
        }
        Capsule().frame(height: 11).padding(.bottom, 112)
        shape(128, 226, round: 38).overlay(alignment: .top) { Capsule().frame(width: 42, height: 10).padding(.top, 28) }
      }
    }
    .foregroundStyle(.black).padding(EdgeInsets(top: 48, leading: 70, bottom: 54, trailing: 70)).frame(width: 1200, height: 630).background(field)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 1
    let picture = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: ProcessInfo.processInfo.environment["IDK_WEBSITE"]!).appending(path: "preview.png"))
  }
}
