import Foundation

/// The conversations of one device, and what is being sent there. Only in memory.
public struct MessageStore: Sendable {
  static let mostConversations = 5000, mostMessages = 5000

  public struct Conversation: Sendable, Identifiable, Equatable {
    public let id: Int64
    /// Oldest first, without drafts.
    public internal(set) var messages: [TextMessage] = []
    public internal(set) var hasOlder = true
    /// Whether more is known than its newest message.
    public internal(set) var isLoaded = false
    public internal(set) var isUnread = false
    public internal(set) var people = People.unknown
    /// For its title, which is needed before it is certain who belongs to it.
    public internal(set) var addresses: [String] = []
    public internal(set) var time: Int64 = 0
  }
  public enum People: Sendable, Equatable {
    case one(String), group([String])
    /// A name in place of a number.
    case noReply(String)
    case unknown
  }
  public enum Target: Hashable, Sendable { case conversation(Int64), number(String) }
  public enum OutgoingState: Sendable, Equatable { case sending, notSent, unconfirmed }
  /// Sent from here, and not yet seen among the device's messages.
  public struct Outgoing: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let target: Target
    public let address: String
    public let text: String
    public let sim: Int64?
    public internal(set) var state = OutgoingState.sending
    /// The device's copy, which isn't shown as long as this is.
    var copy: TextMessage.ID?
    /// A message that is older, or was known by then, can't be this one.
    let earliest: Int64, since: Int
    public var isOnDevice: Bool { copy != nil }
  }

  private struct Known: Sendable {
    var messages: [TextMessage.ID: (message: TextMessage, stamp: Int, came: Date)] = [:]
    var hasOlder = true, isLoaded = false
    var openedUpTo = Int64.min
    /// The newest one when the connection ended. More can have come since than is known.
    var seam: Int64?
  }

  private var known: [Int64: Known] = [:]
  private var shown: [Int64: Conversation] = [:]
  private var claimed: Set<TextMessage.ID> = []
  private var started: [UUID: Int64] = [:]
  private var startedNumbers: [String: Int64] = [:]
  /// Newest first.
  public private(set) var conversations: [Conversation] = []
  public private(set) var outgoing: [Outgoing] = []
  /// Grows with everything that comes. Remember it when asking for a page.
  public private(set) var stamp = 0

  public init() {}

  public func conversation(_ id: Int64) -> Conversation? { shown[id] }
  /// The conversation that the user's own messages to this number have turned up in.
  public func started(to number: String) -> Int64? { startedNumbers[number].flatMap { shown[$0] == nil ? nil : $0 } }
  /// Where a message to a number has turned up.
  public func conversation(startedBy id: UUID) -> Int64? { started[id] }

  // MARK: What the device has

  /// What came by itself, or as part of the list.
  public mutating func add(_ messages: [TextMessage], now: Date = .now) {
    stamp += 1
    for message in messages { insert(message, now) }
    finish(Set(messages.map(\.id.conversation)))
  }

  /// `before` and `asked` are what was asked for, and `since` the stamp at that moment. What was known by then and is missing in the answer was deleted.
  public mutating func addPage(_ messages: [TextMessage], of id: Int64, before: Int64?, asked: Int, since: Int = .max) {
    let page = messages.filter { $0.id.conversation == id }
    var conversation = known[id] ?? Known()
    let ids = Set(page.map(\.id)), isEnd = page.count < asked
    let oldest = isEnd ? Int64.min : page.map(\.id.time).min() ?? .min
    let isNews = page.contains { conversation.messages[$0.id] == nil }, oldestKnown = conversation.messages.keys.map(\.time).min() ?? .max
    conversation.messages = conversation.messages.filter { key, value in
      ids.contains(key) || key.time < oldest || key.time > before ?? .max || value.stamp > since
    }
    if isEnd || (before != nil && !isNews) { conversation.hasOlder = false }
    if before == nil {
      if !isEnd {
        // Something is missing in between, and is only asked for from the oldest one on.
        let isGap = conversation.seam.map { oldest > $0 } ?? false
        if isGap { conversation.messages = conversation.messages.filter { $0.key.time >= oldest } }
        if isGap || oldest < oldestKnown { conversation.hasOlder = true }
      }
      conversation.seam = nil
    }
    conversation.isLoaded = true
    known[id] = conversation
    stamp += 1
    for message in page { insert(message, .now) }
    finish([id])
  }

  private mutating func insert(_ message: TextMessage, _ now: Date) {
    let old = known[message.id.conversation]?.messages[message.id]
    known[message.id.conversation, default: Known()].messages[message.id] = (message, old?.stamp ?? stamp, old?.came ?? now)
    match(message)
  }

  private mutating func finish(_ ids: Set<Int64>) {
    for id in ids { show(id) }
    if known.count > Self.mostConversations {
      for conversation in shown.values.sorted(by: { ($0.time, $0.id) > ($1.time, $1.id) }).dropFirst(Self.mostConversations) {
        known[conversation.id] = nil
        shown[conversation.id] = nil
      }
    }
    conversations = shown.values.sorted { ($0.time, $0.id) > ($1.time, $1.id) }
  }

  private mutating func show(_ id: Int64) {
    guard var from = known[id], !from.messages.isEmpty else {
      known[id] = nil
      shown[id] = nil
      return
    }
    var all = from.messages.values.map(\.message).sorted { ($0.id.time, $0.id.number) < ($1.id.time, $1.id.number) }
    if all.count > Self.mostMessages {
      for message in all.dropLast(Self.mostMessages) { from.messages[message.id] = nil }
      all.removeFirst(all.count - Self.mostMessages)
      from.hasOlder = false
      known[id] = from
    }
    let hidden = Set(outgoing.compactMap(\.copy))
    let (people, addresses) = Self.people(in: all)
    let newest = all.last { $0.state == .received }
    shown[id] = Conversation(
      id: id, messages: all.filter { $0.state != .draft && !hidden.contains($0.id) }, hasOlder: from.hasOlder, isLoaded: from.isLoaded,
      isUnread: newest.map { $0.isUnread && $0.id.time > from.openedUpTo } ?? false, people: from.isLoaded ? people : .unknown, addresses: addresses, time: all.last?.id.time ?? 0)
  }

  /// A picture from one person can also list the user's own number. An SMS has one address, so it tells for certain.
  private static func people(in messages: [TextMessage]) -> (People, [String]) {
    var different: [String] = []
    for address in messages.reversed().filter({ $0.isCertainlySMS && $0.addresses.count == 1 }).map({ $0.addresses[0] })
    where !different.contains(where: { PhoneNumber.isSame($0, address) }) { different.append(address) }
    if different.isEmpty {
      let largest = messages.reversed().max { $0.addresses.count < $1.addresses.count }?.addresses ?? []
      different = largest.isEmpty ? [] : largest.count > 1 ? largest : [largest[0]]
    }
    switch different.count {
    case 0: return (.unknown, [])
    case 1: return (PhoneNumber.canBeWrittenTo(different[0]) ? .one(different[0]) : .noReply(different[0]), different)
    default: return (.group(different), different)
    }
  }

  /// The user has seen it here. The device can't be told.
  public mutating func open(_ id: Int64) {
    guard let newest = shown[id]?.time, known[id]?.openedUpTo != newest else { return }
    known[id]?.openedUpTo = newest
    finish([id])
  }

  public mutating func removeAll() { self = MessageStore() }

  // MARK: Finding

  /// The conversations with this in a name, a number or a message, newest first. It ignores accents, and upper and lower case.
  public func search(_ text: String, names: ContactBook) -> [Int64] {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return conversations.map(\.id) }
    func fits(_ whole: String) -> Bool { whole.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    // The 0 or 00 at the start is missing in a number with a country code.
    let digits = text.allSatisfy { $0.isNumber || " +-()/.".contains($0) } ? String(text.filter(\.isNumber).drop { $0 == "0" }) : ""
    return conversations.filter { conversation in
      conversation.addresses.contains { address in
        fits(address) || names.name(for: address).map(fits) == true || (!digits.isEmpty && address.filter(\.isNumber).contains(digits))
      } || conversation.messages.contains { fits($0.text) }
    }.map(\.id)
  }

  /// The conversation of a message that a notification was about. nil if that isn't certain.
  public func conversation(of text: String, shownAt date: Date) -> Int64? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    func isClose(_ one: Date, _ limit: TimeInterval, to other: Date) -> Bool { abs(one.timeIntervalSince(other)) <= limit }
    let found = known.filter { _, conversation in
      conversation.messages.values.contains { message, _, came in
        // The device's clock may be a little wrong. When it came here only counts if it was new by then.
        message.state == .received && (isClose(message.date, 60, to: date) || (isClose(came, 60, to: date) && isClose(came, 600, to: message.date)))
          && message.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
      }
    }
    return found.count == 1 ? found.first?.key : nil
  }

  // MARK: Sending

  /// nil if there is nothing to send, or it isn't certain to whom.
  public mutating func begin(_ text: String, to target: Target, now: Date = .now) -> Outgoing? {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    var address: String, sim: Int64?, before: [TextMessage] = []
    let time = Int64(now.timeIntervalSince1970 * 1000), tolerance: Int64 = 600_000
    switch target {
    case .number(let number):
      guard PhoneNumber.canBeWrittenTo(number) else { return nil }
      address = number
      before = shown.values.filter { $0.addresses.count == 1 && PhoneNumber.isSame($0.addresses[0], number) }.flatMap(\.messages)
    case .conversation(let id):
      guard let conversation = shown[id], case .one(let number) = conversation.people else { return nil }
      address = number
      sim = conversation.messages.last { $0.sim != nil }?.sim
      before = conversation.messages
    }
    // Both clocks may differ a little.
    let newest = before.lazy.map(\.id.time).filter { $0 <= time + tolerance }.max() ?? 0
    let earliest = max(newest + 1, time - tolerance)
    let new = Outgoing(id: UUID(), target: target, address: address, text: text, sim: sim, earliest: earliest, since: stamp)
    outgoing.append(new)
    return new
  }

  /// `certainly`: nothing has left this Mac.
  public mutating func fail(_ id: UUID, certainly: Bool) { change(id, to: certainly ? .notSent : .unconfirmed) }
  /// It took too long.
  public mutating func expire(_ id: UUID) { change(id, to: .unconfirmed) }
  public mutating func connectionEnded() {
    for message in outgoing { change(message.id, to: .unconfirmed) }
    for (id, conversation) in known where conversation.seam == nil { known[id]?.seam = conversation.messages.keys.map(\.time).max() }
  }

  private mutating func change(_ id: UUID, to state: OutgoingState) {
    guard let index = outgoing.firstIndex(where: { $0.id == id }), outgoing[index].state == .sending else { return }
    outgoing[index].state = state
  }

  public mutating func discard(_ id: UUID) {
    guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
    if let copy = outgoing.remove(at: index).copy {
      claimed.insert(copy)
      finish([copy.conversation])
    }
  }

  /// Whether this message is one of ours. Equal ones are taken in the order they were sent.
  private mutating func match(_ message: TextMessage) {
    guard [.sent, .sending, .failed].contains(message.state), !claimed.contains(message.id) else { return }
    if let index = outgoing.firstIndex(where: { $0.copy == message.id }) { return follow(message, at: index) }
    let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines), seen = known[message.id.conversation]?.messages[message.id]?.stamp ?? stamp
    let fitting = outgoing.indices.filter { index in
      let mine = outgoing[index]
      guard message.id.time >= mine.earliest, seen > mine.since, mine.state != .notSent, mine.text.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return false }
      // A second one can only be the same if it was given a new number once it was sent.
      if mine.copy != nil, message.state != .sent { return false }
      switch mine.target {
      case .conversation(let id): return id == message.id.conversation
      case .number(let number): return message.addresses.count == 1 && PhoneNumber.isSame(message.addresses[0], number)
      }
    }
    guard let index = fitting.first(where: { outgoing[$0].copy == nil }) ?? fitting.first else { return }
    if let old = outgoing[index].copy {
      known[old.conversation]?.messages[old] = nil
      claimed.insert(old)
    }
    outgoing[index].copy = message.id
    if case .number(let number) = outgoing[index].target {
      started[outgoing[index].id] = message.id.conversation
      startedNumbers[number] = message.id.conversation
    }
    follow(message, at: index)
  }

  private mutating func follow(_ message: TextMessage, at index: Int) {
    switch message.state {
    case .sent:
      claimed.insert(message.id)
      outgoing.remove(at: index)
    case .failed: outgoing[index].state = .notSent
    default: break
    }
  }
}
