import Carbon

/// The key that types a character, and whether it needs Shift.
struct LayoutKey: Equatable, Sendable {
  let code: UInt16
  let needsShift: Bool
}

/// Every character that a keyboard layout types with one key, with or without Shift. Some layouts use other keys while
/// Command is held.
func keys(in layout: Data, withCommand: Bool = false) -> [Character: LayoutKey] {
  guard layout.count >= MemoryLayout<UCKeyboardLayout>.size else { return [:] }
  return layout.withUnsafeBytes { bytes in
    guard let pointer = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return [:] }
    var keys: [Character: LayoutKey] = [:]
    for (command, needsShift) in withCommand ? [(cmdKey, false), (cmdKey, true), (0, false), (0, true)] : [(0, false), (0, true)] {
      // Main keys only: the number pad types the same digits, but isn't what shortcuts expect.
      for code in UInt16(0)...50 {
        var deadKeys: UInt32 = 0, length = 0
        var text = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
          pointer, code, UInt16(kUCKeyActionDown), UInt32((command | (needsShift ? shiftKey : 0)) >> 8), UInt32(LMGetKbdType()),
          OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &deadKeys, text.count, &length, &text)
        guard status == noErr, length > 0 else { continue }
        let typed = String(decoding: text[..<length], as: UTF16.self)
        if let character = typed.first, typed.count == 1, keys[character] == nil { keys[character] = LayoutKey(code: code, needsShift: needsShift) }
      }
    }
    return keys
  }
}

/// The layouts to look in: the current one, then the one macOS uses for shortcuts when that has no Latin letters.
@MainActor func currentLayouts() -> [Data] {
  [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()].compactMap { source in
    source.flatMap { layoutData($0.takeRetainedValue()) }
  }
}

func layoutData(_ source: TISInputSource) -> Data? {
  guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
  return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
}
