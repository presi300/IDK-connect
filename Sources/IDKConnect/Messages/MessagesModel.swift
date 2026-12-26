import AppKit
import KDEConnectKit
import Observation

/// What the model asks the device through. A new one comes with each connection.
struct MessagesLine: Sendable {
  var page: @Sendable (_ conversation: Int64, _ before: Int64?) async throws -> [TextMessage]
  var file: @Sendable (TextMessage.File) async throws -> [UInt8]
  var askAgain: @Sendable () async -> Void
}

/// One device's text messages, for its window. Nothing of it is ever saved.
@MainActor @Observable final class MessagesModel {
  typealias Target = MessageStore.Target
  typealias Send = @Sendable (_ text: String, _ address: String, _ sim: Int64?) async throws -> Void

  struct Times: Sendable {
    /// Until then, a message has to show up on the device.
    var confirm = Duration.seconds(60)
    /// The device may not tell by itself how sending ended.
    var recheck: [Duration] = [.seconds(3), .seconds(10), .seconds(30)]
  }

  let deviceID: String
  private(set) var deviceName: String
  private(set) var store = MessageStore()
  private(set) var contacts = ContactBook()
  private(set) var selection: Target?
  private(set) var isLoading = false
  /// The conversation that the device didn't answer for.
  private(set) var failedPage: Int64?
  private(set) var isLoadingOlder = false
  private(set) var drafts: [Target: String] = [:]
  var isWritingNew = false {
    didSet {
      if isWritingNew { (viewed, wantsCursor) = (nil, nil) } else if oldValue { markRead() }
    }
  }
  /// Changes when the user goes to another conversation, but not when a new one gets its place on the device.
  private(set) var place = 0
  /// Where the cursor goes as soon as there is a field. Only the user decides that, never something that arrives.
  private(set) var wantsCursor: Target?
  private(set) var olderFailed = false
  var searchText = ""
  /// Whether the user is looking at the window.
  var isInFront = false { didSet { if isInFront { markRead() } } }
  private var line: MessagesLine?
  private var isSilent = false
  /// Whether the device has told all it has, or nothing at all.
  private(set) var hasList = false
  private var contactsSilent = false
  @ObservationIgnored private var needsReload = false
  @ObservationIgnored private var fresh: Set<Int64> = []
  @ObservationIgnored private let send: Send
  @ObservationIgnored var times = Times()

  init(deviceID: String, deviceName: String, send: @escaping Send) {
    self.deviceID = deviceID
    self.deviceName = deviceName
    self.send = send
  }

  var isConnected: Bool { line != nil }
  var guide: MessagesGuide? {
    if !isConnected { return .away(device: deviceName) }
    if store.conversations.isEmpty { return isSilent ? .silent(device: deviceName) : .asking }
    return contactsSilent ? .contactsMissing(device: deviceName) : nil
  }

  // MARK: What the device tells

  func rename(_ name: String) { if name != deviceName { deviceName = name } }

  func connected(_ line: MessagesLine) {
    self.line = line
    (isSilent, contactsSilent, fresh, needsReload, olderFailed) = (false, false, [], true, false)
  }

  func handle(_ event: MessagesEvent) {
    switch event {
    case .started: break
    case .messages(let messages):
      isSilent = false
      store.add(messages)
      afterChange()
      // Not sooner: before it has started, the device answers that there is nothing.
      if needsReload {
        needsReload = false
        reloadSelection()
      }
    case .listEnded:
      hasList = true
      reloadSelection()
    case .silent: (isSilent, hasList) = (true, true)
    case .contacts(let cards):
      contactsSilent = false
      contacts.set(cards)
      pictures = [:]
    case .contactsSilent: contactsSilent = true
    case .stopped:
      line = nil
      (isLoading, isLoadingOlder) = (false, false)
      store.connectionEnded()
    }
  }

  func tryAgain() {
    guard let line else { return }
    (isSilent, contactsSilent) = (false, false)
    Task { await line.askAgain() }
  }

  private func afterChange() {
    follow()
    markRead()
  }

  private func markRead() { if isInFront, !isWritingNew, viewed == nil, case .conversation(let id)? = selection { store.open(id) } }

  // MARK: Conversations

  func title(of conversation: MessageStore.Conversation) -> String {
    conversation.addresses.isEmpty ? "Unknown" : conversation.addresses.map(name).joined(separator: ", ")
  }
  func name(for address: String) -> String { contacts.name(for: address) ?? address }

  /// Messages to numbers without a conversation yet.
  var newNumbers: [String] {
    var numbers: [String] = []
    for message in store.outgoing {
      if case .number(let number) = message.target, conversation(with: number) == nil, !numbers.contains(number) { numbers.append(number) }
    }
    return numbers
  }

  /// What was sent there and isn't among the device's messages yet.
  func outgoing(in target: Target) -> [MessageStore.Outgoing] {
    store.outgoing.filter { message in
      if message.target == target { return true }
      guard case .number(let number) = message.target, case .conversation(let id) = target else { return false }
      return conversation(with: number) == id
    }
  }
  func hasProblem(_ target: Target) -> Bool { outgoing(in: target).contains { $0.state != .sending } }

  /// Only if it is written the same. Whom a message goes to is never guessed.
  private func conversation(with number: String) -> Int64? {
    store.conversations.first { $0.addresses.count == 1 && PhoneNumber.isEqual($0.addresses[0], number) }?.id
  }

  /// `toWrite` puts the cursor into the field.
  func select(_ target: Target?, toWrite: Bool = false) {
    guard let target else { selection = nil; return }
    isWritingNew = false
    wantsCursor = toWrite ? target : nil
    if selection != target {
      viewed = nil
      selection = target
      place += 1
      olderFailed = false
      failedPage = nil
    }
    markRead()
    load()
  }

  func startNew(to number: String) {
    let number = number.trimmingCharacters(in: .whitespaces)
    guard PhoneNumber.canBeWrittenTo(number) else { return }
    select(conversation(with: number).map(Target.conversation) ?? .number(number), toWrite: true)
  }
  func cursorIsElsewhere() { wantsCursor = nil }

  private func reloadSelection() {
    if case .conversation(let id)? = selection { fresh.remove(id) }
    load()
  }

  /// Gets the newest messages, once for each connection.
  func load() {
    if case .conversation(let id)? = selection { load(id) }
  }
  private func load(_ id: Int64) {
    guard let line, !fresh.contains(id) else { return }
    fresh.insert(id)
    if selection == .conversation(id) { (failedPage, isLoading) = (nil, true) }
    let stamp = store.stamp
    Task {
      let page = try? await line.page(id, nil)
      if selection == .conversation(id) { isLoading = false }
      guard isConnected else { return }
      guard let page else {
        fresh.remove(id)
        if selection == .conversation(id) { failedPage = id }
        return
      }
      store.addPage(page, of: id, before: nil, asked: MessagesHandler.pageSize, since: stamp)
      afterChange()
    }
  }

  func loadOlder() async {
    guard case .conversation(let id)? = selection, let line, !isLoadingOlder, let conversation = store.conversation(id), conversation.isLoaded, conversation.hasOlder,
          let oldest = conversation.messages.first?.id.time else { return }
    (isLoadingOlder, olderFailed) = (true, false)
    defer { isLoadingOlder = false }
    let stamp = store.stamp
    guard let page = try? await line.page(id, oldest), isConnected else {
      if selection == .conversation(id) { olderFailed = true }
      return
    }
    store.addPage(page, of: id, before: oldest, asked: MessagesHandler.pageSize, since: stamp)
  }

  /// All of them, unless the user searches.
  var found: [MessageStore.Conversation] {
    guard isSearching else { return store.conversations }
    let ids = Set(store.search(searchText, names: contacts))
    return store.conversations.filter { ids.contains($0.id) }
  }
  var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  // MARK: Pictures and files

  struct FileID: Hashable { let message: TextMessage.ID, part: Int64 }
  enum FileState: Equatable { case loading, saved(URL), failed(String) }
  /// The picture that is shown whole.
  struct Viewed {
    let id: FileID
    let file: TextMessage.File
    let message: TextMessage
    var image: NSImage?
    var bytes: [UInt8]?
  }
  private(set) var viewed: Viewed?
  private var fileStates: [FileID: FileState] = [:]
  /// Puts it into Downloads.
  @ObservationIgnored var saveFile: @Sendable (_ bytes: [UInt8], _ name: String, _ date: Date) async throws -> URL = { _, _, _ in throw TransferError.cannotSave }
  @ObservationIgnored var showInFinder: (URL) -> Void = { _ in }
  @ObservationIgnored private var fetching: [FileID: Task<[UInt8], any Error>] = [:]
  @ObservationIgnored private var pictures: [String: NSImage?] = [:]
  @ObservationIgnored private var previews: [FileID: NSImage?] = [:]

  func fileState(_ file: TextMessage.File, of message: TextMessage) -> FileState? { fileStates[FileID(message: message.id, part: file.part)] }

  /// Of a contact.
  func picture(for address: String) -> NSImage? {
    // Also when it is known already, so that the view notices new contacts.
    _ = contacts.count
    if let known = pictures[address] { return known }
    let picture = contacts.picture(for: address).flatMap { MessagePictures.image($0, longestSide: 64) }
    pictures[address] = .some(picture)
    return picture
  }
  func preview(_ file: TextMessage.File, of message: TextMessage) -> NSImage? {
    guard let bytes = file.preview else { return nil }
    let id = FileID(message: message.id, part: file.part)
    if let known = previews[id] { return known }
    if previews.count >= 300 { previews = [:] }
    let preview = MessagePictures.image(bytes, longestSide: 440)
    previews[id] = .some(preview)
    return preview
  }

  func view(_ file: TextMessage.File, of message: TextMessage) async {
    let id = FileID(message: message.id, part: file.part)
    guard viewed?.id != id || viewed?.bytes == nil else { return }
    viewed = Viewed(id: id, file: file, message: message, image: preview(file, of: message))
    guard let bytes = await bytes(of: file, id), viewed?.id == id else { return }
    viewed?.bytes = bytes
    let image = await Task.detached { MessagePictures.image(bytes, longestSide: 3000) }.value
    guard viewed?.id == id else { return }
    if let image { viewed?.image = image } else { fileStates[id] = .failed("This picture can't be shown here. You can save it.") }
  }
  func closeViewer() {
    viewed = nil
    markRead()
  }

  func save(_ file: TextMessage.File, of message: TextMessage) async {
    let id = FileID(message: message.id, part: file.part)
    guard let bytes = await bytes(of: file, id) else { return }
    do { fileStates[id] = .saved(try await saveFile(bytes, MessagePictures.fileName(kind: file.kind, date: message.date), message.date)) }
    catch { fileStates[id] = .failed(transferProblem(error as? TransferError ?? .cannotSave)) }
  }

  /// nil if it can't be had, which its state then says.
  private func bytes(of file: TextMessage.File, _ id: FileID) async -> [UInt8]? {
    if let viewed, viewed.id == id, let bytes = viewed.bytes { return bytes }
    guard let line else {
      fileStates[id] = .failed("\(deviceName) isn't connected.")
      return nil
    }
    fileStates[id] = .loading
    let task = fetching[id] ?? Task { try await line.file(file) }
    fetching[id] = task
    defer { fetching[id] = nil }
    do {
      let bytes = try await task.value
      if fileStates[id] == .loading { fileStates[id] = nil }
      return bytes
    } catch {
      let line = switch error {
      case MessagesError.silent: "\(deviceName) didn't send it."
      case PayloadError.tooLarge: "It's larger than 25 MB."
      case MessagesError.notConnected, ManagerError.notConnected: "\(deviceName) isn't connected."
      default: "It didn't arrive completely."
      }
      fileStates[id] = .failed(line)
      return nil
    }
  }

  // MARK: Writing

  func setDraft(_ text: String, for target: Target) { drafts[target] = text.isEmpty ? nil : text }

  func canWrite(to target: Target) -> Bool {
    switch target {
    case .number: true
    case .conversation(let id): if case .one? = store.conversation(id)?.people { true } else { false }
    }
  }

  /// Sends what is typed for `target`, which stays the same whatever else is chosen meanwhile.
  func sendDraft(to target: Target) {
    guard isConnected, let text = drafts[target], begin(text, to: target) else { return }
    drafts[target] = nil
  }

  /// Only what the user asks for. Nothing is sent again by itself.
  func sendAgain(_ id: UUID) {
    guard isConnected, let old = store.outgoing.first(where: { $0.id == id }), old.state != .sending, begin(old.text, to: old.target) else { return }
    store.discard(id)
  }
  func discard(_ id: UUID) { store.discard(id) }

  private func begin(_ text: String, to target: Target) -> Bool {
    guard let new = store.begin(text, to: target) else { return false }
    Task { [send] in
      do { try await send(new.text, new.address, new.sim) }
      catch { return store.fail(new.id, certainly: error as? ManagerError == .notConnected) }
      await watch(new)
    }
    return true
  }

  private func watch(_ message: MessageStore.Outgoing) async {
    let start = ContinuousClock.now
    for time in times.recheck where time < times.confirm {
      try? await Task.sleep(until: start + time)
      guard let now = store.outgoing.first(where: { $0.id == message.id }), now.state == .sending else { return }
      if now.isOnDevice || time != times.recheck.first { await lookAgain(now) }
    }
    try? await Task.sleep(until: start + times.confirm)
    store.expire(message.id)
  }

  private func lookAgain(_ message: MessageStore.Outgoing) async {
    guard let line else { return }
    let known: Int64? = switch message.target {
    case .conversation(let id): id
    case .number: store.conversation(startedBy: message.id)
    }
    guard let id = known else { return }
    let stamp = store.stamp
    guard let page = try? await line.page(id, nil), isConnected else { return }
    store.addPage(page, of: id, before: nil, asked: MessagesHandler.pageSize, since: stamp)
    afterChange()
  }

  /// A new conversation has its place on the device now. The user may be typing, there or elsewhere, and must not notice.
  private func follow() {
    guard case .number(let number)? = selection, let id = store.started(to: number) else { return }
    // Before that, it isn't known whether it can be written to, and the field would go away for a moment.
    guard store.conversation(id)?.isLoaded == true else { return load(id) }
    if let draft = drafts.removeValue(forKey: .number(number)) { drafts[.conversation(id)] = [drafts[.conversation(id)], draft].compactMap { $0 }.joined(separator: "\n") }
    if wantsCursor == selection { wantsCursor = .conversation(id) }
    selection = .conversation(id)
  }
}
