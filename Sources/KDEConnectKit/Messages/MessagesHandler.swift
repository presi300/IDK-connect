import Foundation

public enum MessagesError: Error, Equatable { case notConnected, silent }

public enum MessagesEvent: Sendable {
  /// The device can be asked now.
  case started
  case messages([TextMessage])
  /// The newest message of every conversation is there.
  case listEnded
  /// The device answers nothing. It may have no messages, or may not be allowed to read them.
  case silent
  case contacts([String: ContactCard]), contactsSilent
  case stopped
}

/// Asks a device for its text messages and contacts, and hears of new ones.
public actor MessagesHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.sms.messages", "kdeconnect.sms.attachment_file", "kdeconnect.contacts.response_uids_timestamps", "kdeconnect.contacts.response_vcards"]
  public static let sends: Set<String> = ["kdeconnect.sms.request", "kdeconnect.sms.request_conversations", "kdeconnect.sms.request_conversation", "kdeconnect.sms.request_attachment",
                                          "kdeconnect.contacts.request_all_uids_timestamps", "kdeconnect.contacts.request_vcards_by_uid"]
  public static let pageSize = 50

  public struct Times: Sendable {
    /// Without an answer for so long, there won't be one.
    public var answer = Duration.seconds(10), file = Duration.seconds(15)
    /// Nothing marks the end of the list but quiet.
    public var quiet = Duration.seconds(2)
    /// How long a larger answer may still follow a small one.
    public var settle = Duration.seconds(1)
    public var group = Duration.milliseconds(100)
    public init() {}
    public init(answer: Duration, file: Duration, quiet: Duration, settle: Duration, group: Duration) {
      (self.answer, self.file, self.quiet, self.settle, self.group) = (answer, file, quiet, settle, group)
    }
  }

  /// A question whose answer hasn't come yet. The device doesn't say which packet answers which.
  private struct Question {
    let id: Int
    let accepts: @Sendable (Packet) -> Fit
    let waiter: CheckedContinuation<Packet, any Error>
    var candidate: Packet?
  }
  private enum Fit { case no, maybe, yes }

  private let wantsContacts: @Sendable () async -> Bool
  private let fetch: @Sendable (Packet) async throws -> [UInt8]
  private let decline: @Sendable (Packet) async -> Void
  private let times: Times
  private let log: ConnectionLog?
  private let onEvent: @Sendable (MessagesEvent, MessagesHandler) async -> Void

  private var send: (@Sendable (Packet) async throws -> Void)?
  private var generation = 0
  private var work: [Task<Void, Never>] = []
  private var nextID = 0
  private var questions: [String: Question] = [:]
  /// Those who want to ask the same kind of question, in order.
  private var queues: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var busy: Set<String> = []

  private var waiting: [TextMessage] = []
  private var flushing: Task<Void, Never>?
  private var lastArrival: ContinuousClock.Instant?
  private var isListing = false

  public init(wantsContacts: @escaping @Sendable () async -> Bool, fetch: @escaping @Sendable (Packet) async throws -> [UInt8], decline: @escaping @Sendable (Packet) async -> Void = { _ in },
              times: Times = .init(), log: ConnectionLog? = nil, onEvent: @escaping @Sendable (MessagesEvent, MessagesHandler) async -> Void) {
    self.wantsContacts = wantsContacts
    self.fetch = fetch
    self.decline = decline
    self.times = times
    self.log = log
    self.onEvent = onEvent
  }

  // MARK: The connection

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    stop()
    self.send = send
    let generation = generation
    await onEvent(.started, self)
    if generation == self.generation { start() }
  }

  public func disconnected() async {
    stop()
    await onEvent(.stopped, self)
  }

  private func stop() {
    generation += 1
    send = nil
    for task in work { task.cancel() }
    work = []
    flushing?.cancel()
    flushing = nil
    waiting = []
    isListing = false
    let open = questions
    questions = [:]
    for question in open.values { question.waiter.resume(throwing: MessagesError.notConnected) }
  }

  public func askAgain() {
    guard send != nil else { return }
    for task in work { task.cancel() }
    start()
  }

  private func start() {
    lastArrival = nil
    isListing = true
    work = [Task { await self.list() }, Task { await self.contacts() }]
  }

  // MARK: The list

  private func list() async {
    let began = ContinuousClock.now
    do {
      try await transmit(Packet(type: "kdeconnect.sms.request_conversations"))
      await log?.add("asked for text messages")
      while lastArrival == nil {
        if ContinuousClock.now - began > times.answer {
          await log?.add("no answer about text messages")
          if !Task.isCancelled { await onEvent(.silent, self) }
          // They may still come, once the device's user allows it.
          while lastArrival == nil { try await Task.sleep(for: times.quiet) }
        }
        try await Task.sleep(for: times.group)
      }
      await log?.add("text messages came after \((ContinuousClock.now - began).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
      while let last = lastArrival, ContinuousClock.now - last < times.quiet { try await Task.sleep(for: times.group) }
      await flush()
      guard !Task.isCancelled else { return }
      isListing = false
      await onEvent(.listEnded, self)
    } catch {}
  }

  public func receive(_ packet: Packet) async {
    guard send != nil else { return }
    switch packet.type {
    case "kdeconnect.sms.messages":
      let messages = TextMessage.all(in: packet)
      lastArrival = .now
      switch answer(packet) {
      case .yes: break
      case .maybe, .no: take(messages)
      }
    case "kdeconnect.sms.attachment_file": if answer(packet) != .yes { await decline(packet) }
    default: _ = answer(packet)
    }
  }

  /// Many can come at once, so they are passed on in groups.
  private func take(_ messages: [TextMessage]) {
    guard !messages.isEmpty else { return }
    waiting += messages
    guard flushing == nil else { return }
    flushing = Task {
      do { try await Task.sleep(for: times.group) } catch { return }
      flushing = nil
      await flush()
    }
  }
  private func flush() async {
    guard !waiting.isEmpty else { return }
    let messages = waiting
    waiting = []
    await onEvent(.messages(messages), self)
  }

  // MARK: Questions

  private func transmit(_ packet: Packet) async throws {
    guard let send else { throw MessagesError.notConnected }
    do { try await send(packet) } catch { throw MessagesError.notConnected }
  }

  /// Only one question of a kind is open at any time.
  private func ask(_ packet: Packet, kind: String, within limit: Duration, accepts: @escaping @Sendable (Packet) -> Fit) async throws -> Packet {
    let generation = generation
    if busy.contains(kind) { await withCheckedContinuation { queues[kind, default: []].append($0) } } else { busy.insert(kind) }
    defer { if queues[kind]?.isEmpty == false { queues[kind]?.removeFirst().resume() } else { busy.remove(kind) } }
    guard send != nil, generation == self.generation else { throw MessagesError.notConnected }
    nextID += 1
    let id = nextID
    let timer = Task {
      try await Task.sleep(for: limit)
      end(kind, id, .failure(MessagesError.silent))
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { waiter in
        guard !Task.isCancelled else { return waiter.resume(throwing: CancellationError()) }
        questions[kind] = Question(id: id, accepts: accepts, waiter: waiter)
        Task { do { try await transmit(packet) } catch { end(kind, id, .failure(error)) } }
      }
    } onCancel: { Task { await self.end(kind, id, .failure(CancellationError())) } }
  }

  private func end(_ kind: String, _ id: Int, _ result: Result<Packet, any Error>) {
    guard let question = questions[kind], question.id == id else { return }
    questions[kind] = nil
    if case .failure(MessagesError.silent) = result, let candidate = question.candidate { return question.waiter.resume(returning: candidate) }
    question.waiter.resume(with: result)
  }

  private func answer(_ packet: Packet) -> Fit {
    let kind = packet.type
    guard let question = questions[kind] else { return .no }
    let fit = question.accepts(packet)
    switch fit {
    case .no: break
    case .yes: end(kind, question.id, .success(packet))
    case .maybe:
      guard question.candidate == nil else { break }
      questions[kind]?.candidate = packet
      Task {
        try? await Task.sleep(for: times.settle)
        end(kind, question.id, .success(packet))
      }
    }
    return fit
  }

  // MARK: Pages and files

  /// The newest messages of a conversation, or those up to `before`. Throws if there is no answer.
  public func page(of conversation: Int64, before: Int64?) async throws -> [TextMessage] {
    var body: [String: JSONValue] = ["threadID": .int(conversation), "numberToRequest": .int(Int64(Self.pageSize))]
    if let before { body["rangeStartTimestamp"] = .int(before) }
    // A few of them can also be new ones or part of the list, which the device sends by itself. The same few twice are all there are.
    var few: Set<TextMessage.ID>?
    for _ in 0..<3 {
      let last = few
      let reply = try await ask(Packet(type: "kdeconnect.sms.request_conversation", body: body), kind: "kdeconnect.sms.messages", within: times.answer) { packet in
        let messages = TextMessage.all(in: packet)
        guard messages.allSatisfy({ $0.id.conversation == conversation && $0.id.time <= before ?? .max }) else { return .no }
        return messages.count > 3 || Set(messages.map(\.id)) == last ? .yes : .maybe
      }
      let messages = TextMessage.all(in: reply), ids = Set(messages.map(\.id))
      if messages.count > 3 || ids == last {
        await flush()
        return messages
      }
      few = ids
    }
    throw MessagesError.silent
  }

  public func file(_ file: TextMessage.File) async throws -> [UInt8] {
    let request = Packet(type: "kdeconnect.sms.request_attachment", body: ["part_id": .int(file.part), "unique_identifier": .string(file.name)])
    let name = file.name
    return try await fetch(try await ask(request, kind: "kdeconnect.sms.attachment_file", within: times.file) { $0.string("filename") == name ? .yes : .no })
  }

  // MARK: Contacts

  private func contacts() async {
    guard await wantsContacts(), !Task.isCancelled else { return }
    do {
      let list = try await ask(Packet(type: "kdeconnect.contacts.request_all_uids_timestamps"), kind: "kdeconnect.contacts.response_uids_timestamps", within: times.answer) { _ in .yes }
      let ids = Array((list.strings("uids") ?? []).prefix(ContactBook.most))
      var cards: [String: ContactCard] = [:], missed = 0
      for start in stride(from: 0, to: ids.count, by: 20) where missed < 3 {
        let wanted = Array(ids[start..<min(start + 20, ids.count)]), all = Set(wanted)
        do {
          let reply = try await ask(Packet(type: "kdeconnect.contacts.request_vcards_by_uid", body: ["uids": .array(wanted.map(JSONValue.string))]),
                                    kind: "kdeconnect.contacts.response_vcards", within: times.answer) { all.isSuperset(of: $0.strings("uids") ?? []) ? .yes : .no }
          for id in wanted { if let card = reply.string(id).flatMap(ContactCard.init) { cards[id] = card } }
          missed = 0
        } catch MessagesError.silent { missed += 1 }
      }
      guard !Task.isCancelled else { return }
      await onEvent(.contacts(cards), self)
    } catch MessagesError.silent {
      if !Task.isCancelled { await onEvent(.contactsSilent, self) }
    } catch {}
  }
}
