import Foundation
import IOKit.ps
import KDEConnectKit
import Synchronization

/// This Mac's battery. One object lives as long as the app.
final class MacPower: PowerSource {
  private struct State {
    var streams: [Int: AsyncStream<Void>.Continuation] = [:]
    var nextID = 0
    var source: CFRunLoopSource?
  }
  // The run loop source is only made here and removed in `deinit`.
  private struct Box: @unchecked Sendable { var state = State() }
  private let box = Mutex(Box())

  init() {
    let changed: IOPowerSourceCallbackType = { context in
      guard let context else { return }
      let power = Unmanaged<MacPower>.fromOpaque(context).takeUnretainedValue()
      power.box.withLock { box in for stream in box.state.streams.values { stream.yield() } }
    }
    guard let source = IOPSNotificationCreateRunLoopSource(changed, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else { return }
    let new = Box(state: State(source: source))
    box.withLock { $0 = new }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
  }

  deinit { if let source = box.withLock({ $0 }).state.source { CFRunLoopSourceInvalidate(source) } }

  func battery() -> MacBattery? { Self.read() }

  var changes: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = box.withLock { box in
      box.state.nextID += 1
      box.state.streams[box.state.nextID] = continuation
      return box.state.nextID
    }
    continuation.onTermination = { [weak self] _ in _ = self?.box.withLock { $0.state.streams.removeValue(forKey: id) } }
    return stream
  }

  /// The built-in battery only, not that of a mouse or a UPS.
  static func read() -> MacBattery? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
      guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let current = details[kIOPSCurrentCapacityKey] as? Int, let most = details[kIOPSMaxCapacityKey] as? Int, most > 0 else { continue }
      // Plugged in counts as charging, also when full: the phone would show a falling battery otherwise.
      let isPluggedIn = details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
      return MacBattery(percent: min(max(current * 100 / most, 0), 100), isCharging: isPluggedIn)
    }
    return nil
  }
}
