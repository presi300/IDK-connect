import AppKit
import KDEConnectKit
import SwiftUI

@MainActor final class MacSlidePointer: SlidePointer {
  struct Screen {
    let frame: CGRect
    let isBuiltIn: Bool
  }

  private let screen: () -> CGRect?
  private let show: (CGPoint?) -> Void
  /// How long it stays when the phone falls silent.
  private let patience: Duration
  private var state: (screen: CGRect, point: CGPoint)?
  private var timer: Task<Void, Never>?

  /// `show` gets where the dot belongs, or nil to remove it.
  init(screen: @escaping () -> CGRect?, patience: Duration = .seconds(2), show: @escaping (CGPoint?) -> Void) {
    self.screen = screen
    self.patience = patience
    self.show = show
  }

  convenience init() {
    let window = DotWindow()
    self.init(screen: Self.current) { window.show(at: $0) }
  }

  func move(by change: CGVector) async {
    guard let (screen, point) = state ?? screen().map({ ($0, CGPoint(x: $0.midX, y: $0.midY)) }) else { return }
    let there = CGPoint(x: min(max(point.x + change.dx * screen.width, screen.minX), screen.maxX),
                        y: min(max(point.y - change.dy * screen.width, screen.minY), screen.maxY))
    state = (screen, there)
    show(there)
    timer?.cancel()
    timer = Task { [patience] in
      guard (try? await Task.sleep(for: patience)) != nil else { return }
      await hide()
    }
  }

  func hide() async {
    timer?.cancel()
    guard state != nil else { return }
    state = nil
    show(nil)
  }

  /// A projector or another external screen, since the Mac's own then shows the notes.
  static func audience(_ screens: [Screen], main: CGRect?) -> CGRect? { screens.first { !$0.isBuiltIn }?.frame ?? main }

  private static func current() -> CGRect? {
    let screens = NSScreen.screens.map { screen in
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
      return Screen(frame: screen.frame, isBuiltIn: number.map { CGDisplayIsBuiltin($0) != 0 } ?? false)
    }
    // With only external screens, the one in use is the best guess.
    return screens.contains(where: \.isBuiltIn) ? audience(screens, main: NSScreen.main?.frame) : NSScreen.main?.frame
  }
}

struct DotView: View {
  static let size: CGFloat = 48
  var body: some View {
    Circle().fill(.red).overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2)).shadow(color: .black.opacity(0.4), radius: 4)
      .frame(width: 26, height: 26).frame(width: Self.size, height: Self.size).accessibilityHidden(true)
  }
}

/// Over everything, also full-screen slides, but clicks go through it.
@MainActor private final class DotWindow {
  private lazy var window: NSPanel = {
    let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: DotView.size, height: DotView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: DotView())
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    // Presentations cover the whole screen from a very high level.
    window.level = NSWindow.Level(Int(CGShieldingWindowLevel()) + 1)
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    return window
  }()

  func show(at point: CGPoint?) {
    guard let point else { return window.orderOut(nil) }
    window.setFrameOrigin(CGPoint(x: point.x - DotView.size / 2, y: point.y - DotView.size / 2))
    if !window.isVisible { window.orderFrontRegardless() }
  }
}
