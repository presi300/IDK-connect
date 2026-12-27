import AppKit
import SwiftUI

/// The accent color chosen in System Settings, made readable. Signs that something is going well don't use it:
/// with a red one, "Connected" would look like a problem.
@MainActor @Observable final class Accent {
  static let shared = Accent { chosen }

  /// For text and small signs.
  private(set) var text = Color.link
  /// For what has text on it.
  private(set) var fill = Color.link
  private(set) var onFill = Color.onLink
  @ObservationIgnored private let choice: () -> NSColor?

  /// Nothing for "Multicolor", which leaves the color to each app.
  private static var chosen: NSColor? {
    UserDefaults.standard.object(forKey: "AppleAccentColor") == nil ? nil : .controlAccentColor
  }

  init(choice: @escaping () -> NSColor?) {
    self.choice = choice
    update()
    // As long as the app runs.
    NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.update() }
    }
  }

  func update() {
    guard let choice = choice(), let light = RGB(choice, .aqua), let dark = RGB(choice, .darkAqua) else {
      (text, fill, onFill) = (.link, .link, .onLink)
      return
    }
    let (day, night) = (AccentShades(light, dark: false), AccentShades(dark, dark: true))
    text = Color(light: day.text, dark: night.text)
    fill = Color(light: day.fill, dark: night.fill)
    onFill = Color(light: day.onFill, dark: night.onFill)
  }
}

extension Color {
  @MainActor static var accent: Color { Accent.shared.text }
  @MainActor static var accentFill: Color { Accent.shared.fill }
  @MainActor static var onAccentFill: Color { Accent.shared.onFill }

  fileprivate init(light: RGB, dark: RGB) {
    self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark.color : light.color })
  }
}

/// A color as close to the chosen one as can be read.
struct AccentShades {
  let text, fill, onFill: RGB

  init(_ color: RGB, dark: Bool) {
    // The darkest or lightest thing it is seen on: the bubble of a received message.
    let (behind, far) = dark ? (RGB(0x363636), RGB(0xFFFFFF)) : (RGB(0xE4E4E4), RGB(0x000000))
    text = color.moved(to: far) { $0.contrast(to: behind) >= 4.5 }
    // White text like macOS has, unless the color would have to change a lot for it.
    let white = RGB(0xFFFFFF)
    if color.contrast(to: white) >= 2.9 {
      (fill, onFill) = (color.moved(to: RGB(0x000000)) { $0.contrast(to: white) >= 4.5 }, white)
    } else {
      (fill, onFill) = (color, RGB(0x000000))
    }
  }
}

struct RGB: Equatable {
  let red, green, blue: Double

  init(red: Double, green: Double, blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }
  init(_ hex: Int) { self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }

  @MainActor init?(_ color: NSColor, _ appearance: NSAppearance.Name) {
    var seen: NSColor?
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance { seen = color.usingColorSpace(.sRGB) }
    guard let seen else { return nil }
    self.init(red: seen.redComponent, green: seen.greenComponent, blue: seen.blueComponent)
  }

  var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

  func contrast(to other: RGB) -> Double {
    (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
  }

  private var luminance: Double {
    func part(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    return 0.2126 * part(red) + 0.7152 * part(green) + 0.0722 * part(blue)
  }

  /// The first color on the way to another one that is good enough.
  func moved(to end: RGB, until isEnough: (RGB) -> Bool) -> RGB {
    for step in stride(from: 0.0, to: 1, by: 0.02) {
      let color = RGB(red: red + (end.red - red) * step, green: green + (end.green - green) * step, blue: blue + (end.blue - blue) * step)
      if isEnough(color) { return color }
    }
    return end
  }
}
