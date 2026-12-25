import AppKit
import SwiftUI

/// The menu bar icon and the panel it opens.
@MainActor final class StatusItem: NSObject, NSPopoverDelegate {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let popover = NSPopover()
  private let model: AppModel
  private let onOpen: () -> Void

  init(model: AppModel, onOpen: @escaping () -> Void) {
    self.model = model
    self.onOpen = onOpen
    super.init()
    let content = NSHostingController(rootView: PanelView(model: model))
    content.sizingOptions = .preferredContentSize
    popover.contentViewController = content
    popover.behavior = .transient
    popover.delegate = self
    item.button?.target = self
    item.button?.action = #selector(clicked)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    updateIcon()
  }

  func open() {
    guard let button = item.button, !popover.isShown else { return }
    model.isPanelOpen = true
    onOpen()
    // Without this, a menu bar app's panel gets no keyboard input.
    NSApp.activate()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
  }

  func close() { popover.performClose(nil) }

  func popoverDidClose(_ notification: Notification) { model.isPanelOpen = false }

  @objc private func clicked() {
    if NSApp.currentEvent?.type == .rightMouseUp { return showMenu() }
    if popover.isShown { popover.performClose(nil) } else { open() }
  }

  private func showMenu() {
    let menu = NSMenu()
    menu.addItem(withTitle: "Quit IDK Connect", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    // Set only while it is open, or a left click would show it too.
    item.menu = menu
    item.button?.performClick(nil)
    item.menu = nil
  }

  private func updateIcon() {
    let needsBadge = withObservationTracking { model.needsBadge } onChange: { [weak self] in
      Task { @MainActor in self?.updateIcon() }
    }
    item.button?.image = Self.icon(badge: needsBadge)
    item.button?.setAccessibilityLabel(needsBadge ? "IDK Connect, a phone wants to pair" : "IDK Connect")
  }

  private static func icon(badge: Bool) -> NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
    guard let symbol = NSImage(systemSymbolName: "laptopcomputer.and.iphone", accessibilityDescription: nil)?
      .withSymbolConfiguration(configuration) else { return nil }
    let image = NSImage(size: symbol.size, flipped: false) { bounds in
      symbol.draw(in: bounds)
      guard badge else { return true }
      let dot = NSRect(x: bounds.maxX - 7, y: bounds.maxY - 7, width: 7, height: 7)
      NSGraphicsContext.current?.compositingOperation = .clear
      NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
      NSGraphicsContext.current?.compositingOperation = .sourceOver
      NSColor.black.setFill()
      NSBezierPath(ovalIn: dot).fill()
      return true
    }
    // The menu bar picks the color.
    image.isTemplate = true
    return image
  }
}
