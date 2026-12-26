import Foundation
import KDEConnectKit
import Testing

private let base: Int64 = 1_700_000_000_123
private func date(_ time: Int64) -> Date { Date(timeIntervalSince1970: Double(time) / 1000) }

@Suite struct MessageSearchTests {
  @Test func search() throws {
    var store = MessageStore(), names = ContactBook()
    names.set(["1": try #require(ContactCard("FN:Zoë Example\r\nTEL:0888 123 456"))])
    store.add([sms(1, in: 7, at: base, from: ["+359888123456"], text: "Hello there"), sms(2, in: 8, at: base + 10, from: ["+359888000000"], text: "Crème brûlée"), sms(3, in: 9, at: base + 20, from: ["Test Bank"], text: "Code 4711")])
    store.addPage([sms(1, in: 7, at: base, from: ["+359888123456"], text: "Hello there"), sms(4, in: 7, at: base - 10, from: ["+359888123456"], text: "An old one")], of: 7, before: nil, asked: 50)
    func find(_ text: String) -> [Int64] { store.search(text, names: names) }
    #expect(find("zoe") == [7] && find("HELLO") == [7] && find("creme") == [8] && find("old one") == [7])
    #expect(find("0888 123") == [7] && find("+359 888") == [8, 7] && find("888123456") == [7])
    #expect(find("test b") == [9] && find("4711") == [9])
    #expect(find("  ") == [9, 8, 7] && find("nothing") == [])
  }

  @Test func theMessageOfABanner() {
    var store = MessageStore()
    let came = date(base + 5000)
    store.add([sms(1, in: 7, at: base, text: "OK"), sms(2, in: 8, at: base - 7_200_000, text: "OK"), sms(3, in: 9, at: base, type: 2, text: "Mine")], now: came)
    #expect(store.conversation(of: "OK", shownAt: came.addingTimeInterval(50)) == 7)
    #expect(store.conversation(of: " OK\n", shownAt: came) == 7)
    #expect(store.conversation(of: "OK", shownAt: came.addingTimeInterval(70)) == nil)
    #expect(store.conversation(of: "Other", shownAt: came) == nil && store.conversation(of: "", shownAt: came) == nil)
    #expect(store.conversation(of: "Mine", shownAt: came) == nil, "only received ones")
    // The device tells again. That is not when it came.
    store.add([sms(1, in: 7, at: base, text: "OK")], now: came.addingTimeInterval(500))
    #expect(store.conversation(of: "OK", shownAt: came.addingTimeInterval(500)) == nil)
    // Two people said the same.
    store.add([sms(5, in: 10, at: base + 1000, text: "OK")], now: came)
    #expect(store.conversation(of: "OK", shownAt: came) == nil)
  }

  /// The click started the app, so the list comes long after the banner. Or the device's clock is a little wrong.
  @Test func bothTimesCount() {
    var store = MessageStore()
    store.add([sms(1, in: 7, at: base, text: "Early")], now: date(base + 300_000))
    #expect(store.conversation(of: "Early", shownAt: date(base + 2000)) == 7)
    store.add([sms(2, in: 7, at: base, text: "Slow clock")], now: date(base + 200_000))
    #expect(store.conversation(of: "Slow clock", shownAt: date(base + 201_000)) == 7)
  }
}
