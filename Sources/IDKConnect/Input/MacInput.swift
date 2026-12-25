import AppKit
import Carbon
import KDEConnectKit
import Synchronization

/// Moves the pointer and types, as if from a real mouse and keyboard. Needs the Accessibility permission.
final class MacInput: InputSink {
  private let permission: any InputPermission
  private let doubleClickInterval: Duration
  private let queue = DispatchQueue(label: "IDKConnect.MacInput", qos: .userInteractive)
  /// The keys of each layout to look in, best first.
  private let layouts = Mutex<[[Character: LayoutKey]]>([])

  @MainActor init(permission: any InputPermission) {
    self.permission = permission
    doubleClickInterval = .seconds(NSEvent.doubleClickInterval)
    readLayouts()
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.readLayouts() }
    }
  }

  @MainActor private func readLayouts() {
    let current = currentLayouts().map(keys(in:))
    layouts.withLock { $0 = current }
  }

  var isAllowed: Bool { permission.isGranted }

  func surface() -> InputSurface {
    var displays = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
    CGGetActiveDisplayList(UInt32(displays.count), &displays, &count)
    return InputSurface(
      pointer: CGEvent(source: nil)?.location ?? .zero, displays: displays.prefix(Int(count)).map(CGDisplayBounds),
      doubleClickInterval: doubleClickInterval)
  }

  func post(_ events: [InputEvent]) {
    queue.async { [self] in
      for event in events { for native in self.native(event) { native.post(tap: .cghidEventTap) } }
    }
  }

  /// The macOS events for one of ours.
  func native(_ event: InputEvent) -> [CGEvent] {
    // Keys held on the Mac's own keyboard don't mix with what the phone types.
    let keyboard = CGEventSource(stateID: .privateState)
    switch event {
    case .move(let point, let isDragging):
      return [CGEvent(mouseEventSource: nil, mouseType: isDragging ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: point, mouseButton: .left)]
        .compactMap { $0 }
    case .button(let button, let isDown, let point, let clicks):
      let (type, number): (CGEventType, CGMouseButton) = switch button {
      case .left: (isDown ? .leftMouseDown : .leftMouseUp, .left)
      case .right: (isDown ? .rightMouseDown : .rightMouseUp, .right)
      case .middle: (isDown ? .otherMouseDown : .otherMouseUp, .center)
      }
      let native = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: number)
      native?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
      return [native].compactMap { $0 }
    case .scroll(let dx, let dy):
      return [CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)].compactMap { $0 }
    case .text(let character):
      return press(0, flags: [], text: character, keyboard)
    case .key(let code, let modifiers):
      return press(code, flags: modifiers.flags, text: nil, keyboard)
    case .shortcut(let character, let modifiers):
      let plain = Character(character.lowercased())
      guard let key = layouts.withLock({ layouts in layouts.lazy.compactMap { $0[plain] }.first }) else {
        return press(0, flags: modifiers.flags, text: String(character), keyboard)
      }
      return press(key.code, flags: key.needsShift ? modifiers.flags.union(.maskShift) : modifiers.flags, text: nil, keyboard)
    }
  }

  private func press(_ code: UInt16, flags: CGEventFlags, text: String?, _ source: CGEventSource?) -> [CGEvent] {
    [true, false].compactMap { isDown in
      let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
      if let text {
        let units = Array(text.utf16)
        event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        event?.flags = flags
      } else {
        // Added to what macOS sets by itself, such as the mark of an arrow key.
        event?.flags.formUnion(flags)
      }
      return event
    }
  }
}

extension Modifiers {
  fileprivate var flags: CGEventFlags {
    var flags: CGEventFlags = []
    if contains(.command) { flags.insert(.maskCommand) }
    if contains(.option) { flags.insert(.maskAlternate) }
    if contains(.control) { flags.insert(.maskControl) }
    if contains(.shift) { flags.insert(.maskShift) }
    return flags
  }
}
