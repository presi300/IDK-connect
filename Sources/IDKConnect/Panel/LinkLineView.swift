import SwiftUI

/// This Mac and the phone, and what is between them.
struct LinkLineView: View {
  let state: LinkLineState
  /// Shown whenever the phone is connected, whatever the line shows.
  var battery: Int?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    drawing
      .id(kind)
      .transition(.opacity)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: kind)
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

  private var drawing: some View {
    Canvas { context, size in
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
        context.fill(Path(roundedRect: sheet, cornerRadius: 3), with: .style(Color.link))
        for y in [28.0, 33, 38] { line(CGPoint(x: x - 4.5, y: y), CGPoint(x: x + 4.5, y: y), Color.onLink, width: 1.5) }
      }
      let dots: [CGFloat] = [0.1, 9.2]

      // The Mac.
      context.stroke(Path(roundedRect: CGRect(x: 6, y: 13, width: 44, height: 30), cornerRadius: 4), with: .style(.primary), lineWidth: 2.5)
      line(CGPoint(x: 2.5, y: 50), CGPoint(x: 53.5, y: 50), .primary)

      switch state {
      case .connected: link(from: 66, to: 250, Color.link)
      case .connecting: link(from: 66, to: 250, .secondary, dash: dots)
      case .pairing: link(from: 66, to: 250, Color.link, dash: dots)
      case .transferring(let direction, let percent):
        link(from: 66, to: 250, Color.link)
        // The line is narrower than the way, so that the tile covers neither device. Without motion it stays in the middle.
        let way = reduceMotion ? 0.5 : percent.map { CGFloat($0) / 100 } ?? 0.5
        tile(at: 82 + 152 * (direction == .toDevice ? way : 1 - way))
      case .dropping:
        link(from: 66, to: 248, Color.link)
        line(CGPoint(x: 236, y: 21), CGPoint(x: 248, y: 32), Color.link)
        line(CGPoint(x: 236, y: 43), CGPoint(x: 248, y: 32), Color.link)
      case .brokenNearMac:
        link(from: 66, to: 83, .secondary, dash: dots)
        cross(at: 102)
        link(from: 120, to: 250, .secondary, dash: dots)
      case .brokenNearPhone:
        link(from: 66, to: 196, .secondary)
        cross(at: 214)
        link(from: 233, to: 250, .secondary, dash: dots)
      }

      if let battery, battery > 0 {
        let height = 42 * CGFloat(battery) / 100
        let level = CGRect(x: 266.5, y: 53 - height, width: 19, height: height)
        context.fill(Path(roundedRect: level, cornerRadius: min(2.5, height / 2)), with: .style(Color.link))
      }

      // The phone.
      context.stroke(Path(roundedRect: CGRect(x: 262, y: 7, width: 28, height: 50), cornerRadius: 6), with: .style(.primary), lineWidth: 2.5)
    }
  }
}
