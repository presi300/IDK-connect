import Synchronization
import Testing
@testable import KDEConnectKit

struct SignalTests {
  private func received(_ body: [String: JSONValue]) async -> [[MobileSignal]] {
    let all = Mutex<[[MobileSignal]]>([])
    await SignalHandler { signals in all.withLock { $0.append(signals) } }.receive(Packet(type: "kdeconnect.connectivity_report", body: body))
    return all.withLock { $0 }
  }
  private func sim(_ level: JSONValue, _ network: String? = nil, slot: Int64? = nil, name: String? = nil) -> JSONValue {
    var fields = ["signalStrength": level]
    fields["networkType"] = network.map { .string($0) }
    fields["slot"] = slot.map { .int($0) }
    fields["name"] = name.map { .string($0) }
    return .object(fields)
  }

  @Test func readsEachSIMInTheOrderOfItsSlot() async {
    let body: [String: JSONValue] = ["signalStrengths": .object(["3": sim(.int(4), "5G", slot: 2, name: "Work"), "11": sim(.int(1), "LTE", slot: 1, name: "Home")])]
    #expect(await received(body) == [[MobileSignal(level: 1, network: "LTE", carrier: "Home"), MobileSignal(level: 4, network: "5G", carrier: "Work")]])
  }

  /// Older versions of the app don't send slots. "10" must not come before "9".
  @Test func withoutSlotsItGoesByNumber() async {
    let body: [String: JSONValue] = ["signalStrengths": .object(["10": sim(.int(2)), "9": sim(.int(3))])]
    #expect(await received(body).first?.map(\.level) == [3, 2])
  }

  @Test func toleratesWhatMakesNoSense() async {
    let body: [String: JSONValue] = ["signalStrengths": .object([
      "1": sim(.int(99), "Unknown"), "2": sim(.int(-5), "A name that is much too long\nfor this"), "3": .string("?"), "4": sim(.string("3")), "x": sim(.int(1)),
    ])]
    let signals = await received(body).first ?? []
    #expect(signals.map(\.level) == [4, 0, 1] && signals[0].network == nil)
    #expect(signals[1].network == nil)
  }

  /// In flight mode the phone sends an empty list.
  @Test func anEmptyListClears() async {
    #expect(await received(["signalStrengths": .object([:])]) == [[]])
    #expect(await received([:]).isEmpty)
  }
}
