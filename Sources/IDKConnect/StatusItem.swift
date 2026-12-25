import AppKit
import SwiftUI

/// The menu bar icon and the panel it opens.
@MainActor final class StatusItem: NSObject, NSPopoverDelegate, NSWindowDelegate, NSDraggingDestination {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let popover = NSPopover()
  private let model: AppModel
  private let onOpen: () -> Void
  private var hovering: Task<Void, Never>?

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
    item.button?.window?.registerForDraggedTypes(Shared.types)
    item.button?.window?.delegate = self
    updateIcon()
  }

  // MARK: Dropping on the icon

  func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard model.canShare, Shared(sender.draggingPasteboard) != nil else { return [] }
    model.isDraggingOver = true
    item.button?.highlight(true)
    // Staying there for a moment opens the panel, which shows where it would go.
    hovering = Task {
      guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
      open()
    }
    return .copy
  }

  func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { model.canShare ? .copy : [] }
  func draggingExited(_ sender: (any NSDraggingInfo)?) { endDragging() }
  func draggingEnded(_ sender: any NSDraggingInfo) { endDragging() }
  func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    endDragging()
    return model.drop(sender.draggingPasteboard)
  }

  private func endDragging() {
    hovering?.cancel()
    model.isDraggingOver = false
    if !popover.isShown { item.button?.highlight(false) }
  }

  func open() {
    guard let button = item.button, !popover.isShown else { return }
    model.isPanelOpen = true
    onOpen()
    // Without this, a menu bar app's panel gets no keyboard input.
    NSApp.activate()
    popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
  }

  func close() { popover.performClose(nil) }

  func popoverDidClose(_ notification: Notification) { model.isPanelOpen = false }

  @objc private func clicked() {
    if NSApp.currentEvent?.type == .rightMouseUp { return showMenu() }
    if popover.isShown { popover.performClose(nil) } else { open() }
  }

  static func menuItems(for model: AppModel) -> [NSMenuItem] {
    let send = ActionItem("Send files…", key: "") { if let device = model.selected { model.chooseFiles(device) } }
    send.isEnabled = model.canShare
    return [
      send, ActionItem("Settings…", key: ",") { model.openSettings() }, .separator(),
      NSMenuItem(title: "Quit IDK Connect", action: #selector(NSApplication.terminate), keyEquivalent: "q"),
    ]
  }

  private func showMenu() {
    let menu = NSMenu()
    menu.autoenablesItems = false
    Self.menuItems(for: model).forEach(menu.addItem)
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
    item.button?.setAccessibilityLabel(needsBadge ? "IDK Connect, a device wants to pair" : "IDK Connect")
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

/// A menu item that does what it is given.
private final class ActionItem: NSMenuItem {
  private let run: () -> Void

  init(_ title: String, key: String, run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(chosen), keyEquivalent: key)
    target = self
  }
  required init(coder: NSCoder) { fatalError("not used") }
  @objc private func chosen() { run() }
}
