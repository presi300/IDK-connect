import AppKit
import SwiftUI
import Testing
@testable import IDKConnect

/// The app's color follows the one chosen in the Mac's settings, as long as it can be read.
@MainActor struct AccentTests {
  /// What macOS 26 has for each choice, light and dark.
  nonisolated static let choices: [(name: String, light: Int, dark: Int)] = [
    ("red", 0xE0383E, 0xFF5257), ("orange", 0xF7821B, 0xF7821B), ("yellow", 0xFFC726, 0xFFC600), ("green", 0x62BA46, 0x62BA46),
    ("blue", 0x007AFF, 0x007AFF), ("purple", 0x953D96, 0xA550A7), ("pink", 0xF74F9E, 0xF74F9E), ("graphite", 0x989898, 0x8C8C8C),
    ("white", 0xFFFFFF, 0xFFFFFF), ("black", 0x000000, 0x000000)]

  @Test(arguments: choices.indices) func readable(_ index: Int) {
    let choice = Self.choices[index]
    for (value, dark) in [(choice.light, false), (choice.dark, true)] {
      let shades = AccentShades(RGB(value), dark: dark)
      // The panel, and the bubble of a received message, which can have a link in it.
      for behind in dark ? [0x1E1E1E, 0x353535] : [0xFFFFFF, 0xE5E5E5] {
        #expect(shades.text.contrast(to: RGB(behind)) >= 4.5, "\(choice.name), dark: \(dark)")
      }
      #expect(shades.shape.contrast(to: RGB(dark ? 0x1E1E1E : 0xFFFFFF)) >= 3, "\(choice.name), dark: \(dark)")
      #expect(shades.onShape.contrast(to: shades.shape) >= 4.5, "\(choice.name), dark: \(dark)")
      #expect(shades.onFill.contrast(to: shades.fill) >= 4.5, "\(choice.name), dark: \(dark)")
    }
  }

  @Test func staysCloseToTheChoice() {
    // Bright ones keep their color and get dark text. The others are at most a little darker, for white text.
    #expect(AccentShades(RGB(0xFFC726), dark: false).fill == RGB(0xFFC726))
    let red = AccentShades(RGB(0xE0383E), dark: false)
    #expect(red.onFill == RGB(0xFFFFFF) && abs(red.fill.red - RGB(0xE0383E).red) < 0.06)
    #expect(red.shape == red.fill, "the line looks like the button")
    #expect(AccentShades(RGB(0x007AFF), dark: true).onFill == RGB(0xFFFFFF))
  }

  @Test func multicolorIsTheAppsOwnColor() {
    var choice: NSColor?
    let accent = Accent { choice }
    let own = accent.fill
    #expect(NSColor(own).usingColorSpace(.sRGB) == NSColor(.link).usingColorSpace(.sRGB))
    choice = .systemRed
    accent.update()
    #expect(accent.fill != own)
    choice = nil
    accent.update()
    #expect(NSColor(accent.fill).usingColorSpace(.sRGB) == NSColor(.link).usingColorSpace(.sRGB))
  }

  @Test func followsAChangeAtOnce() async throws {
    var choice: NSColor?
    let accent = Accent { choice }
    choice = .systemRed
    let before = accent.fill
    NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
    for _ in 0..<100 where accent.fill == before { try await Task.sleep(for: .milliseconds(10)) }
    #expect(accent.fill != before)
  }
}
