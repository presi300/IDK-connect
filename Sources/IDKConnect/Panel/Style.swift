import AppKit
import SwiftUI

extension Color {
  /// The app's own color, for a Mac set to "Multicolor". Views use the accent colors, see Accent.
  static let link = Color(light: 0x0A7562, dark: 0x5FD0B5)
  static let onLink = Color(light: 0xFFFFFF, dark: 0x0C2B24)
  /// Text that matters less. The system's own gray is too faint on white (4.0 to 1).
  static let quiet = Color(light: 0x5F5F5F, dark: 0xB0B0B0)
  /// What needs attention.
  static let warning = Color(light: 0xB35300, dark: 0xFFB357)

  private init(light: Int, dark: Int) {
    self.init(nsColor: NSColor(name: nil) { appearance in
      let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    })
  }
}

/// The panel's buttons: full width, and in the accent color for the main one.
struct PanelButtonStyle: ButtonStyle {
  var isMain = false

  func makeBody(configuration: Configuration) -> some View { PanelButton(configuration: configuration, isMain: isMain) }
}

/// A view of its own, so that it follows a change of the accent color.
private struct PanelButton: View {
  let configuration: ButtonStyleConfiguration
  let isMain: Bool
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    configuration.label
      .fontWeight(.medium)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, minHeight: 32)
      .foregroundStyle(isMain ? AnyShapeStyle(Color.onAccentFill) : AnyShapeStyle(.primary))
      .background(isMain ? AnyShapeStyle(Color.accentFill) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 8))
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
      .contentShape([.interaction, .focusEffect], .rect(cornerRadius: 8))
  }
}

/// A list that scrolls once it has more than a few rows. Then only the visible ones are drawn.
struct PanelList<Item: Identifiable, Row: View>: View {
  let items: [Item]
  var spacing: CGFloat = 14
  @ViewBuilder let row: (Item) -> Row
  private static var height: CGFloat { 280 }

  var body: some View {
    // Finding out how tall a list is means drawing all of it, so a long one gets the full height without asking.
    if items.count > 8 {
      ScrollView { LazyVStack(alignment: .leading, spacing: spacing) { ForEach(items, content: row) } }.frame(height: Self.height)
    } else {
      ScrollView { VStack(alignment: .leading, spacing: spacing) { ForEach(items, content: row) }.frame(maxWidth: .infinity, alignment: .leading) }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.height)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A large title with a line under it.
struct PanelTitle: View {
  let title: String
  let subtitle: String
  var subtitleStyle = AnyShapeStyle(Color.quiet)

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
  /// Set it in a window of a fixed size, where a text that insists on its height would push everything up.
  var maxLines: Int?

  var body: some View {
    Label {
      Text(text).lineLimit(maxLines).fixedSize(horizontal: false, vertical: maxLines == nil)
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
    }
  }
}
