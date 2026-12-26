import AppKit

/// How far files are, as a ring on the menu bar icon. It fills up and turns from orange to green.
/// It lies above the icon, because the menu bar gives the icon itself a single color.
final class ProgressRing: NSView {
  static let size: CGFloat = 11

  var progress: Double? { didSet { if progress != oldValue { isHidden = progress == nil; needsDisplay = true } } }

  /// Where it is on an icon. The icon leaves this free.
  static func place(on icon: NSRect) -> NSRect { NSRect(x: icon.maxX - size + 2, y: icon.minY - 1, width: size, height: size) }

  static func color(at progress: Double) -> NSColor {
    NSColor(hue: (30 + 100 * min(1, max(0, progress))) / 360, saturation: 0.85, brightness: 0.85, alpha: 1)
  }

  // Clicks and dragged files are for the icon.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let progress else { return }
    let center = NSPoint(x: bounds.midX, y: bounds.midY), radius = bounds.width / 2 - 1.25
    let track = NSBezierPath()
    track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
    track.lineWidth = 2.5
    NSColor.labelColor.withAlphaComponent(0.3).setStroke()
    track.stroke()
    let done = NSBezierPath()
    // A little is there from the start, so that it is seen to have begun.
    done.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * min(1, max(0.04, progress)), clockwise: true)
    done.lineWidth = 2.5
    Self.color(at: progress).setStroke()
    done.stroke()
  }
}
