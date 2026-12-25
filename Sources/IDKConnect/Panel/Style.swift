import AppKit
import SwiftUI

extension Color {
  /// The link, and anything that is going well.
  static let link = Color(light: 0x0A7562, dark: 0x5FD0B5)
  static let onLink = Color(light: 0xFFFFFF, dark: 0x0C2B24)
  /// What needs attention.
  static let warning = Color(light: 0xB35300, dark: 0xFFB357)

  private init(light: Int, dark: Int) {
    self.init(nsColor: NSColor(name: nil) { appearance in
      let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    })
  }
}

/// The panel's buttons: full width, and green for the main one.
struct PanelButtonStyle: ButtonStyle {
  var isMain = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .fontWeight(.medium)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, minHeight: 32)
      .foregroundStyle(isMain ? AnyShapeStyle(Color.onLink) : AnyShapeStyle(.primary))
      .background(isMain ? AnyShapeStyle(Color.link) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 8))
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
      .contentShape(.rect(cornerRadius: 8))
  }
}

/// A large title with a line under it.
struct PanelTitle: View {
  let title: String
  let subtitle: String
  var subtitleStyle = AnyShapeStyle(.secondary)

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
      Text(subtitle).foregroundStyle(subtitleStyle)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// A sentence with a warning sign, so that color isn't the only sign.
struct WarningText: View {
  let text: String

  var body: some View {
    Label {
      Text(text).fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
    }
  }
}
