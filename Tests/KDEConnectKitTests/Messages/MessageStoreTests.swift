import Foundation
import KDEConnectKit
import Testing

private let base: Int64 = 1_700_000_000_123
private let now = Date(timeIntervalSince1970: 1_700_000_100)

@Suite struct MessageStoreReadingTests {
  var store = MessageStore()
  func numbers(_ id: Int64 = 7) -> [Int64] { store.conversation(id)?.messages.map(\.id.number) ?? [] }

  @Test mutating func theSameMessageIsThereOnce() {
    for _ in 0..<3 { store.add([sms(1), sms(1)]) }
    #expect(numbers() == [1])
  }
  @Test mutating func aNewStateReplacesTheOld() {
    store.add([sms(1, type: 4)])
    store.add([sms(1, type: 2)])
    #expect(store.conversation(7)?.messages.map(\.state) == [.sent])
  }
  @Test mutating func sameNumberOfTwoKinds() {
    store.add([sms(1, at: base), sms(1, at: 1_700_000_005_000)])
    #expect(numbers() == [1, 1])
  }
  @Test mutating func inOrderWhateverComesFirst() {
    store.add([sms(3, at: base + 3)])
    store.addPage([sms(2, at: base + 2), sms(3, at: base + 3)], of: 7, before: nil, asked: 2)
    store.addPage([sms(1, at: base + 1), sms(2, at: base + 2)], of: 7, before: base + 2, asked: 2)
    #expect(numbers() == [1, 2, 3])
  }
  @Test mutating func newestConversationFirst() {
    store.add([sms(1, in: 7, at: base), sms(2, in: 8, at: base + 10)])
    #expect(store.conversations.map(\.id) == [8, 7])
    store.add([sms(3, in: 7, at: base + 20)])
    #expect(store.conversations.map(\.id) == [7, 8])
  }
  @Test mutating func whatWasDeletedGoes() {
    store.addPage((1...5).map { sms($0, at: base + $0) }, of: 7, before: nil, asked: 5)
    let stamp = store.stamp
    store.add([sms(6, at: base + 6)])
    // 5 and 3 were deleted. 6 came by itself after the question.
    store.addPage([1, 2, 4].map { sms($0, at: base + $0) }, of: 7, before: nil, asked: 5, since: stamp)
    #expect(numbers() == [1, 2, 4, 6])
  }
  @Test mutating func aPageLeavesOlderOnes() {
    store.addPage((1...4).map { sms($0, at: base + $0) }, of: 7, before: nil, asked: 4)
    store.addPage([3, 4].map { sms($0, at: base + $0) }, of: 7, before: nil, asked: 2)
    #expect(numbers() == [1, 2, 3, 4])
  }
  @Test mutating func aDeletedConversationGoes() {
    store.add([sms(1)])
    store.addPage([], of: 7, before: nil, asked: 50)
    #expect(store.conversations.isEmpty)
  }
  @Test mutating func whenThereIsNothingOlder() {
    store.add([sms(9, at: base + 9)])
    #expect(store.conversation(7)?.hasOlder == true && store.conversation(7)?.isLoaded == false)
    store.addPage([sms(8, at: base + 8), sms(9, at: base + 9)], of: 7, before: nil, asked: 2)
    #expect(store.conversation(7)?.hasOlder == true && store.conversation(7)?.isLoaded == true)
    store.addPage([sms(8, at: base + 8), sms(8, at: base + 8)], of: 7, before: base + 8, asked: 2)
    #expect(store.conversation(7)?.hasOlder == false)
    // Asking for the newest again doesn't forget it.
    store.addPage([sms(8, at: base + 8), sms(9, at: base + 9)], of: 7, before: nil, asked: 2)
    #expect(store.conversation(7)?.hasOlder == false)
    store.addPage([sms(1, in: 8)], of: 8, before: nil, asked: 50)
    #expect(store.conversation(8)?.hasOlder == false)
  }
  @Test mutating func draftsAreNotShown() {
    store.add([sms(1, at: base), sms(2, at: base + 1, type: 3), sms(1, in: 8, type: 3)])
    #expect(numbers() == [1])
    #expect(store.conversations.count == 2)
  }
  @Test mutating func otherConversationsInAPageAreIgnored() {
    store.addPage([sms(1), sms(2, in: 8)], of: 7, before: nil, asked: 50)
    #expect(store.conversations.map(\.id) == [7])
  }
  @Test mutating func limits() {
    store.add((1...5010).map { sms($0, at: base + $0) })
    #expect(numbers().count == 5000 && numbers().first == 11 && store.conversation(7)?.hasOlder == false)
    store.add((1...5010).map { sms(1, in: 100 + $0, at: base + 10_000 + $0) })
    #expect(store.conversations.count == 5000)
    #expect(store.conversation(7) == nil && store.conversations.first?.id == 5110)
  }
  @Test mutating func removingAll() {
    store.addPage([sms(1)], of: 7, before: nil, asked: 50)
    _ = store.begin("Hi", to: .conversation(7), now: now)
    store.removeAll()
    #expect(store.conversations.isEmpty && store.outgoing.isEmpty)
  }

  // MARK: Unread

  @Test mutating func openingMakesRead() {
    store.add([sms(1, at: base, read: 0)])
    #expect(store.conversation(7)?.isUnread == true)
    store.open(7)
    #expect(store.conversation(7)?.isUnread == false)
    store.add([sms(1, at: base, read: 0)])
    #expect(store.conversation(7)?.isUnread == false)
    store.add([sms(2, at: base + 1, read: 0)])
    #expect(store.conversation(7)?.isUnread == true)
    store.add([sms(2, at: base + 1, read: 1)])
    #expect(store.conversation(7)?.isUnread == false)
  }
  @Test mutating func onlyTheNewestReceivedCounts() {
    store.add([sms(1, at: base, read: 0), sms(2, at: base + 1, read: 1)])
    #expect(store.conversation(7)?.isUnread == false)
    store.add([sms(3, at: base + 2, read: 0), sms(4, at: base + 3, type: 2)])
    #expect(store.conversation(7)?.isUnread == true)
  }
}

@Suite struct MessageStoreGapTests {
  var store = MessageStore()
  private func some(_ numbers: ClosedRange<Int64>) -> [TextMessage] { numbers.map { sms($0, at: base + $0 * 1000) } }
  var numbers: [Int64] { store.conversation(7)?.messages.map(\.id.number) ?? [] }

  /// More came while the device was away than fits into one page. What lies between can only be had from the new end on.
  @Test mutating func aGapIsNotHidden() {
    store.addPage(some(1...10), of: 7, before: nil, asked: 10)
    store.addPage(some(1...1), of: 7, before: base + 1000, asked: 10)
    #expect(store.conversation(7)?.hasOlder == false)
    store.connectionEnded()
    store.add(some(40...40))
    store.addPage(some(31...40), of: 7, before: nil, asked: 10)
    #expect(numbers == Array(31...40) && store.conversation(7)?.hasOlder == true)
  }
  @Test mutating func withoutAGapAllStays() {
    store.addPage(some(1...10), of: 7, before: nil, asked: 10)
    store.addPage(some(1...1), of: 7, before: base + 1000, asked: 10)
    store.connectionEnded()
    store.addPage(some(6...15), of: 7, before: nil, asked: 10)
    #expect(numbers == Array(1...15) && store.conversation(7)?.hasOlder == false)
  }
  @Test mutating func theEndWasWrong() {
    store.addPage(some(40...40), of: 7, before: nil, asked: 10)
    #expect(store.conversation(7)?.hasOlder == false)
    store.addPage(some(31...40), of: 7, before: nil, asked: 10)
    #expect(store.conversation(7)?.hasOlder == true)
  }
}

@Suite struct MessageStorePeopleTests {
  var store = MessageStore()
  mutating func check(_ messages: [TextMessage], _ expected: MessageStore.People, _ location: SourceLocation = #_sourceLocation) {
    store.addPage(messages, of: 7, before: nil, asked: 50)
    #expect(store.conversation(7)?.people == expected, sourceLocation: location)
  }
  @Test mutating func one() { check([sms(1)], .one("+359888123456")) }
  @Test mutating func aPictureMayListTwo() {
    check([sms(1), sms(2, at: 1_700_000_009_000, from: ["+359888123456", "+359888000000"])], .one("+359888123456"))
  }
  @Test mutating func theNewestWayToWriteIt() {
    check([sms(1, from: ["0888123456"]), sms(2, at: base + 5, from: ["+359888123456"])], .one("+359888123456"))
  }
  @Test mutating func onlyPicturesFromOne() { check([sms(1, at: 1_700_000_009_000)], .one("+359888123456")) }
  @Test mutating func aGroup() {
    check([sms(1, at: 1_700_000_009_000, from: ["+359888123456", "+359888000000"])], .group(["+359888123456", "+359888000000"]))
  }
  @Test mutating func unclearIsAGroup() {
    // The MMS with one address may come from someone in the group.
    check([sms(1, at: 1_700_000_008_000), sms(2, at: 1_700_000_009_000, from: ["+359888123456", "+359888000000"])], .group(["+359888123456", "+359888000000"]))
  }
  @Test mutating func smsToSeveral() {
    check([sms(1, type: 2, from: ["0888123456"]), sms(2, at: base + 1, type: 2, from: ["0888000000"])], .group(["0888000000", "0888123456"]))
  }
  @Test mutating func aSenderWithoutANumber() { check([sms(1, from: ["Bank"])], .noReply("Bank")) }
  @Test mutating func nobody() { check([sms(1, from: [])], .unknown) }
  @Test mutating func unknownUntilLoaded() {
    store.add([sms(1)])
    #expect(store.conversation(7)?.people == .unknown)
    #expect(store.conversation(7)?.addresses == ["+359888123456"])
  }
}

@Suite struct MessageStoreSendingTests {
  var store = MessageStore()
  init() { store.addPage([sms(1), sms(2, at: base + 1, type: 2, sim: 3, text: "OK")], of: 7, before: nil, asked: 50) }
  let later = base + 90_000
  mutating func send(_ text: String, to target: MessageStore.Target) throws -> MessageStore.Outgoing {
    let new = store.begin(text, to: target, now: now)
    return try #require(new)
  }

  @Test mutating func confirmedByANewMessage() throws {
    let mine = try send(" Hi there\n", to: .conversation(7))
    #expect(mine.text == " Hi there\n" && mine.sim == 3 && mine.address == "+359888123456" && mine.state == .sending)
    store.add([sms(3, at: later, type: 2, text: "Hi there")])
    #expect(store.outgoing.isEmpty)
    #expect(store.conversation(7)?.messages.count == 3)
  }
  @Test mutating func notConfirmedBySomethingElse() {
    _ = store.begin("OK", to: .conversation(7), now: now)
    store.add([sms(2, at: base + 1, type: 2, text: "OK")])           // known
    store.add([sms(3, at: later, type: 1, text: "OK")])              // received
    store.add([sms(4, at: later, type: 2, text: "Other")])           // another text
    store.add([sms(5, in: 8, at: later, type: 2, text: "OK")])       // another conversation
    store.add([sms(6, at: later, type: 3, text: "OK")])              // a draft
    store.addPage([sms(7, at: base - 50, type: 2, text: "OK")], of: 7, before: base, asked: 50)  // an old one that wasn't loaded yet
    #expect(store.outgoing.map(\.state) == [.sending])
  }
  @Test mutating func twoEqualOnesNeedTwo() throws {
    let first = try send("OK", to: .conversation(7)), second = try send("OK", to: .conversation(7))
    for _ in 0..<3 { store.add([sms(3, at: later, type: 2, text: "OK")]) }
    #expect(store.outgoing.map(\.id) == [second.id] && first.id != second.id)
    store.add([sms(3, at: later, type: 2, text: "OK"), sms(4, at: later + 5, type: 2, text: "OK")])
    #expect(store.outgoing.isEmpty)
  }
  @Test mutating func shownOnceWhileThePhoneSends() {
    _ = store.begin("Hi", to: .conversation(7), now: now)
    store.add([sms(3, at: later, type: 4, text: "Hi")])
    #expect(store.outgoing.map(\.state) == [.sending])
    #expect(store.outgoing[0].isOnDevice)
    #expect(store.conversation(7)?.messages.count == 2)
    store.add([sms(3, at: later, type: 2, text: "Hi")])
    #expect(store.outgoing.isEmpty && store.conversation(7)?.messages.count == 3)
  }
  @Test mutating func anotherIDInTheEnd() {
    _ = store.begin("Hi", to: .conversation(7), now: now)
    store.add([sms(3, at: later, type: 4, text: "Hi")])
    store.add([sms(4, at: later + 1000, type: 2, text: "Hi")])
    #expect(store.outgoing.isEmpty && store.conversation(7)?.messages.map(\.id.number) == [1, 2, 4])
  }
  @Test mutating func failedOnThePhone() throws {
    let mine = try send("Hi", to: .conversation(7))
    store.add([sms(3, at: later, type: 4, text: "Hi")])
    store.add([sms(3, at: later, type: 5, text: "Hi")])
    #expect(store.outgoing.map(\.state) == [.notSent])
    #expect(store.conversation(7)?.messages.count == 2)
    // Its user tried again there.
    store.add([sms(3, at: later, type: 2, text: "Hi")])
    #expect(store.outgoing.isEmpty)
    store.discard(mine.id)
    #expect(store.conversation(7)?.messages.count == 3)
  }
  @Test mutating func endings() throws {
    let a = try send("a", to: .conversation(7)), b = try send("b", to: .conversation(7))
    let c = try send("c", to: .conversation(7)), d = try send("d", to: .conversation(7))
    store.fail(a.id, certainly: true)
    store.fail(b.id, certainly: false)
    store.expire(c.id)
    #expect(store.outgoing.map(\.state) == [.notSent, .unconfirmed, .unconfirmed, .sending])
    store.expire(a.id)
    store.connectionEnded()
    #expect(store.outgoing.map(\.state) == [.notSent, .unconfirmed, .unconfirmed, .unconfirmed])
    // Late, but there. What certainly wasn't sent isn't confirmed by an equal one.
    store.add([sms(3, at: later, type: 2, text: "c"), sms(4, at: later, type: 2, text: "a")])
    #expect(store.outgoing.map(\.id) == [a.id, b.id, d.id])
    store.discard(b.id)
    #expect(store.outgoing.map(\.id) == [a.id, d.id])
  }
  mutating func refuse(_ text: String, to target: MessageStore.Target) {
    let new = store.begin(text, to: target, now: now)
    #expect(new == nil)
  }
  @Test mutating func whatCannotBeAnswered() {
    store.addPage([sms(1, in: 8, from: ["Bank"])], of: 8, before: nil, asked: 50)
    store.addPage([sms(1, in: 9, at: 1_700_000_009_000, from: ["1", "2"])], of: 9, before: nil, asked: 50)
    store.add([sms(1, in: 10)])
    for id in [8, 9, 10, 11] as [Int64] { refuse("Hi", to: .conversation(id)) }
    refuse(" \n ", to: .conversation(7))
    refuse("Hi", to: .number("Bank"))
    #expect(store.outgoing.isEmpty)
  }
  @Test mutating func aNewConversation() throws {
    let mine = try send("Hi", to: .number("0888 999 999"))
    #expect(mine.address == "0888 999 999" && mine.sim == nil)
    #expect(store.conversation(startedBy: mine.id) == nil)
    store.add([sms(1, in: 20, at: later, type: 2, from: ["+359888777777"], text: "Hi")])
    #expect(store.outgoing.count == 1)
    store.add([sms(1, in: 21, at: later, type: 2, from: ["+359888999999"], text: "Hi")])
    #expect(store.outgoing.isEmpty)
    #expect(store.conversation(startedBy: mine.id) == 21)
  }
  @Test mutating func anOldConversationDoesNotConfirmANewOne() {
    _ = store.begin("Hi", to: .number("0888999999"), now: now)
    // The list is still coming in.
    store.add([sms(1, in: 21, at: base - 5_000_000, type: 2, from: ["+359888999999"], text: "Hi")])
    #expect(store.outgoing.count == 1)
  }
  /// It went out from the phone a few minutes ago, to the same number written in another way, and the phone tells it again.
  @Test mutating func whatWasKnownBeforeConfirmsNothing() {
    let old = sms(3, at: base + 60_000, type: 2, text: "OK")
    store.add([old])
    _ = store.begin("OK", to: .number("0888123456"), now: now)
    store.add([old])
    store.addPage([sms(1), old], of: 7, before: nil, asked: 50)
    #expect(store.outgoing.map(\.state) == [.sending])
    // Nor one from before that wasn't loaded yet.
    store.add([sms(4, at: base + 50_000, type: 2, text: "OK")])
    #expect(store.outgoing.map(\.state) == [.sending])
    store.add([sms(5, at: later, type: 2, text: "OK")])
    #expect(store.outgoing.isEmpty)
  }
  @Test mutating func aDateFarInTheFuture() {
    store.add([sms(3, at: base + 1_000_000_000_000, type: 1, text: "Broken")])
    _ = store.begin("Hi", to: .conversation(7), now: now)
    store.add([sms(4, at: later, type: 2, text: "Hi")])
    #expect(store.outgoing.isEmpty)
  }
  @Test mutating func theSecondOfTwoIsFaster() throws {
    let first = try send("OK", to: .conversation(7))
    _ = try send("OK", to: .conversation(7))
    store.add([sms(3, at: later, type: 4, text: "OK")])
    store.add([sms(4, at: later + 5, type: 2, text: "OK")])
    #expect(store.outgoing.map(\.id) == [first.id])
    store.add([sms(3, at: later, type: 2, text: "OK")])
    #expect(store.outgoing.isEmpty)
  }
  @Test mutating func theClockOfTheDeviceMayDiffer() {
    _ = store.begin("Hi", to: .conversation(7), now: now.addingTimeInterval(300))
    store.add([sms(3, at: later, type: 2, text: "Hi")])
    #expect(store.outgoing.isEmpty)
  }
}
