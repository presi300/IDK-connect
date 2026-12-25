import Carbon
import Testing
@testable import IDKConnect

@MainActor
struct KeyboardLayoutTests {
  private func layout(_ name: String) -> Data? {
    let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
    return sources?.first.flatMap(layoutData)
  }

  @Test func findsKeysInLayouts() throws {
    let us = keys(in: try #require(layout("US")))
    #expect(us["c"] == LayoutKey(code: 8, needsShift: false))
    #expect(us["?"] == LayoutKey(code: 44, needsShift: true))
    #expect(us["1"] == LayoutKey(code: 18, needsShift: false))
    #expect(us["é"] == nil)
    let french = keys(in: try #require(layout("French")))
    #expect(french["a"] == LayoutKey(code: 12, needsShift: false))
    #expect(french["1"] == LayoutKey(code: 18, needsShift: true))
  }

  /// This layout is Dvorak for typing and QWERTY for shortcuts.
  @Test func commandMayUseOtherKeys() throws {
    let dvorak = try #require(layout("DVORAK-QWERTYCMD"))
    #expect(keys(in: dvorak)["c"]?.code == 34)
    #expect(keys(in: dvorak, withCommand: true)["c"]?.code == 8)
    let us = keys(in: try #require(layout("US")), withCommand: true)
    #expect(us["c"] == LayoutKey(code: 8, needsShift: false) && us["?"] == LayoutKey(code: 44, needsShift: true))
  }

  @Test func currentLayoutsHaveLatinLetters() {
    #expect(currentLayouts().contains { keys(in: $0)["c"] != nil })
  }

  @Test func ignoresDamagedLayouts() { #expect(keys(in: Data()).isEmpty) }
}
