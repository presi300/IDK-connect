import SwiftUI

/// This Mac and the phone, and what is between them.
struct LinkLineView: View {
  let state: LinkLineState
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
  private var kind: LinkLineState { if case .connected = state { .connected(battery: nil) } else { state } }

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
      let dots: [CGFloat] = [0.1, 9.2]

      // The Mac.
      context.stroke(Path(roundedRect: CGRect(x: 6, y: 13, width: 44, height: 30), cornerRadius: 4), with: .style(.primary), lineWidth: 2.5)
      line(CGPoint(x: 2.5, y: 50), CGPoint(x: 53.5, y: 50), .primary)

      switch state {
      case .connected(let battery):
        link(from: 66, to: 250, Color.link)
        if let battery, battery > 0 {
          let height = 42 * CGFloat(battery) / 100
          let level = CGRect(x: 266.5, y: 53 - height, width: 19, height: height)
          context.fill(Path(roundedRect: level, cornerRadius: min(2.5, height / 2)), with: .style(Color.link))
        }
      case .connecting: link(from: 66, to: 250, .secondary, dash: dots)
      case .pairing: link(from: 66, to: 250, Color.link, dash: dots)
      case .brokenNearMac:
        link(from: 66, to: 83, .secondary, dash: dots)
        cross(at: 102)
        link(from: 120, to: 250, .secondary, dash: dots)
      case .brokenNearPhone:
        link(from: 66, to: 196, .secondary)
        cross(at: 214)
        link(from: 233, to: 250, .secondary, dash: dots)
      }

      // The phone.
      context.stroke(Path(roundedRect: CGRect(x: 262, y: 7, width: 28, height: 50), cornerRadius: 6), with: .style(.primary), lineWidth: 2.5)
    }
  }
}
