import KDEConnectKit
import SwiftUI

/// This Mac and the other device, and what is between them.
struct LinkLineView: View {
  let state: LinkLineState
  var type = DeviceType.phone
  /// Shown whenever the device is connected, whatever the line shows.
  var battery: Int?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    drawing
      .id([AnyHashable(kind), AnyHashable(type)])
      .transition(.opacity)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: kind)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: type)
      // The panel's width inside its padding. Fixed, or it would shrink when height is short.
      .frame(width: 304, height: 304 * 64 / 296)
      .accessibilityElement()
      .accessibilityLabel(state.accessibilityText)
      .accessibilityAddTraits(.isImage)
  }

  /// The state without the battery level, which changes often and shouldn't cause a fade.
  private var kind: LinkLineState {
    switch state {
    case .connected: .connected(battery: nil)
    case .transferring(let direction, _): .transferring(direction, percent: nil)
    default: state
    }
  }

  /// Where the device is drawn, or the screen of one with a stand or keyboard.
  private var screen: CGRect {
    switch type {
    case .phone: CGRect(x: 262, y: 7, width: 28, height: 50)
    case .tablet: CGRect(x: 252, y: 7, width: 38, height: 50)
    case .laptop: CGRect(x: 246, y: 13, width: 44, height: 30)
    case .desktop, .tv, .unknown: CGRect(x: 242, y: 9, width: 48, height: 33)
    }
  }

  private var drawing: some View {
    // Read here and not while drawing, so that a change is noticed.
    let accent = Color.accentShape, onAccent = Color.onAccentShape
    return Canvas { context, size in
      context.scaleBy(x: size.width / 296, y: size.height / 64)
      func line(_ from: CGPoint, _ to: CGPoint, _ style: some ShapeStyle, width: CGFloat = 3, dash: [CGFloat] = []) {
        let path = Path { $0.move(to: from); $0.addLine(to: to) }
        context.stroke(path, with: .style(style), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
      }
      func link(from start: CGFloat, to end: CGFloat, _ style: some ShapeStyle, dash: [CGFloat] = []) {
        line(CGPoint(x: start, y: 32), CGPoint(x: end, y: 32), style, dash: dash)
      }
      func cross(at x: CGFloat) {
        line(CGPoint(x: x - 7, y: 25), CGPoint(x: x + 7, y: 39), Color.warning, width: 3.5)
        line(CGPoint(x: x + 7, y: 25), CGPoint(x: x - 7, y: 39), Color.warning, width: 3.5)
      }
      /// A sheet with a folded corner.
      func tile(at x: CGFloat) {
        let sheet = CGRect(x: x - 9, y: 20, width: 18, height: 24)
        context.fill(Path(roundedRect: sheet.insetBy(dx: -4, dy: -4), cornerRadius: 6), with: .style(.background))
        context.fill(Path(roundedRect: sheet, cornerRadius: 3), with: .style(accent))
        for y in [28.0, 33, 38] { line(CGPoint(x: x - 4.5, y: y), CGPoint(x: x + 4.5, y: y), onAccent, width: 1.5) }
      }
      let dots: [CGFloat] = [0.1, 9.2]
      let screen = screen
      /// Where the line ends. A laptop's keyboard is wider than its screen.
      let end = screen.minX - (type == .laptop ? 16 : 12)

      // The Mac.
      context.stroke(Path(roundedRect: CGRect(x: 6, y: 13, width: 44, height: 30), cornerRadius: 4), with: .style(.primary), lineWidth: 2.5)
      line(CGPoint(x: 2.5, y: 50), CGPoint(x: 53.5, y: 50), .primary)

      switch state {
      case .connected: link(from: 66, to: end, accent)
      case .connecting: link(from: 66, to: end, .secondary, dash: dots)
      case .pairing: link(from: 66, to: end, accent, dash: dots)
      case .transferring(let direction, let percent):
        link(from: 66, to: end, accent)
        // The line is narrower than the way, so that the tile covers neither device. Without motion it stays in the middle.
        let way = reduceMotion ? 0.5 : percent.map { CGFloat($0) / 100 } ?? 0.5
        tile(at: 82 + (end - 98) * (direction == .toDevice ? way : 1 - way))
      case .dropping:
        link(from: 66, to: end - 2, accent)
        line(CGPoint(x: end - 14, y: 21), CGPoint(x: end - 2, y: 32), accent)
        line(CGPoint(x: end - 14, y: 43), CGPoint(x: end - 2, y: 32), accent)
      case .brokenNearMac:
        link(from: 66, to: 83, .secondary, dash: dots)
        cross(at: 102)
        link(from: 120, to: end, .secondary, dash: dots)
      case .brokenNearPhone:
        link(from: 66, to: end - 54, .secondary)
        cross(at: end - 36)
        link(from: end - 17, to: end, .secondary, dash: dots)
      }

      if let battery, battery > 0 {
        let inside = screen.insetBy(dx: 4.5, dy: 4), height = inside.height * CGFloat(battery) / 100
        let level = CGRect(x: inside.minX, y: inside.maxY - height, width: inside.width, height: height)
        context.fill(Path(roundedRect: level, cornerRadius: min(2.5, height / 2)), with: .style(accent))
      }

      // The other device.
      context.stroke(Path(roundedRect: screen, cornerRadius: type == .phone || type == .tablet ? 6 : 4), with: .style(.primary), lineWidth: 2.5)
      switch type {
      case .phone, .tablet: break
      case .laptop: line(CGPoint(x: 242.5, y: 50), CGPoint(x: 293.5, y: 50), .primary)
      case .desktop, .unknown:
        line(CGPoint(x: screen.midX, y: 43), CGPoint(x: screen.midX, y: 53), .primary)
        line(CGPoint(x: screen.midX - 11, y: 54), CGPoint(x: screen.midX + 11, y: 54), .primary)
      case .tv:
        for side in [-14.0, 14] { line(CGPoint(x: screen.midX + side, y: 43), CGPoint(x: screen.midX + side * 1.3, y: 51), .primary) }
      }
    }
  }
}
