import AppKit
import KDEConnectKit

/// Presses the media keys, so macOS decides which app responds. Needs the Accessibility permission.
struct MacMediaKeys: MediaKeys {
  func press(_ key: MediaKey) async {
    await MainActor.run { for event in Self.events(for: key) { event.cgEvent?.post(tap: .cghidEventTap) } }
  }

  /// Down, then up.
  @MainActor static func events(for key: MediaKey) -> [NSEvent] {
    let code = switch key {
    case .playPause: 16
    case .next: 17
    case .previous: 18
    }
    // Subtype 8 is a key of its own kind, such as the media keys. The second byte says down (0xA) or up (0xB).
    return [0xA00, 0xB00].compactMap { state in
      NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state)), timestamp: 0, windowNumber: 0,
                         context: nil, subtype: 8, data1: code << 16 | state, data2: -1)
    }
  }
}
