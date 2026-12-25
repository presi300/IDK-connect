import AppKit
import KDEConnectKit
import Testing
@testable import IDKConnect

@MainActor
struct MacMediaKeysTests {
  /// Makes the events but never posts them.
  @Test(arguments: [(MediaKey.playPause, 16), (.next, 17), (.previous, 18)])
  func events(key: MediaKey, code: Int) {
    let events = MacMediaKeys.events(for: key)
    #expect(events.map(\.type) == [.systemDefined, .systemDefined])
    #expect(events.map(\.subtype.rawValue) == [8, 8])
    #expect(events.map(\.data1) == [code << 16 | 0xA00, code << 16 | 0xB00])
    #expect(events.allSatisfy { $0.cgEvent != nil })
  }

  /// Only reads. Whether it can be adjusted depends on this Mac's output.
  @Test func volumeIsInRange() async {
    if let level = await MacVolume().level() { #expect((0...100).contains(level)) }
  }
}
