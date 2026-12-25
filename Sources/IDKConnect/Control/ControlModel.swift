import Foundation
import KDEConnectKit

/// Controls one phone with this Mac's trackpad and keyboard. Decides what a press or a movement means.
@MainActor @Observable final class ControlModel {
  private enum Press {
    /// Ordinarily, dragging moves the phone's pointer.
    case moving(distance: Double)
    /// A tap, unless it moves or lasts.
    case undecided(distance: Double)
    case holding
  }
  /// How far a tap may move, in points.
  private static let slightly = 4.0
  private static let wheelPause: Duration = .milliseconds(150)
  private static let stepsKey = "hasSeenControlSteps"

  let deviceID: String
  private(set) var deviceName: String
  private(set) var isConnected: Bool
  /// Whether the pointer is hidden and everything goes to the phone.
  private(set) var isLocked = false
  /// Whether keys go to the phone while the window is in front.
  private(set) var hasKeys = false
  var isInFront = true
  private(set) var notice: String?
  private(set) var typingHint: String?
  var showsSteps: Bool { didSet { if !showsSteps { defaults.set(true, forKey: Self.stepsKey) } } }

  @ObservationIgnored var holdTime: Duration = .milliseconds(500)
  /// Lets the trackpad area have the keyboard. false if it can't.
  @ObservationIgnored var focusArea: () -> Bool = { true }
  @ObservationIgnored var forgetUnfinished: () -> Void = {}
  /// Where the trackpad area is on the screen.
  @ObservationIgnored var findArea: () -> CGRect? = { nil }
  @ObservationIgnored private let capture: PointerCapture
  @ObservationIgnored private let manager: ConnectionManager
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var sender: PhoneInputSender?
  /// Tells an old sender's last words from those of the current one.
  @ObservationIgnored private var senderNumber = 0
  @ObservationIgnored private var press: Press?
  @ObservationIgnored private var holdTimer: Task<Void, Never>?
  @ObservationIgnored private var isScrolling = false
  @ObservationIgnored private var wheelTimer: Task<Void, Never>?
  /// How many presses came quickly after each other without moving.
  @ObservationIgnored private var run = 0

  init(device: DeviceSnapshot, manager: ConnectionManager, pointer: any PointerHolder, defaults: UserDefaults) {
    deviceID = device.id
    deviceName = device.name
    isConnected = device.connection == .connected
    typingHint = Self.hint(device)
    capture = PointerCapture(holder: pointer)
    self.manager = manager
    self.defaults = defaults
    showsSteps = !defaults.bool(forKey: Self.stepsKey)
  }

  private static func hint(_ device: DeviceSnapshot) -> String? { device.acceptsTyping == false ? "To type, open a text field on the device." : nil }

  /// nil once it is unpaired.
  func update(_ device: DeviceSnapshot?) {
    let isConnected = device?.connection == .connected
    // Only what changed, or the window would be drawn again for every packet from the phone.
    if let device, device.name != deviceName { deviceName = device.name }
    let hint = device.flatMap(Self.hint)
    if hint != typingHint { typingHint = hint }
    guard isConnected != self.isConnected else { return }
    self.isConnected = isConnected
    notice = nil
    if !isConnected { end() }
  }

  // MARK: Locking

  func lock() {
    // Without the keyboard, Option-Esc wouldn't work.
    guard isConnected, !isLocked, focusArea() else { return }
    endPress()
    notice = nil
    (isLocked, hasKeys) = (true, true)
    capture.start(in: findArea())
  }

  /// Gives the pointer back at once, whatever the phone does.
  func unlock() {
    capture.stop()
    if isLocked { isLocked = false }
    endPress()
  }

  /// Gives back the keyboard as well.
  func stop() {
    unlock()
    forgetUnfinished()
    if hasKeys { hasKeys = false }
  }

  /// Also forgets what hasn't been sent yet.
  func end() {
    stop()
    sender?.finish()
    sender = nil
  }

  // MARK: Pointer

  /// `clicks` is 1 for a single click and 2 for the second press of a double click.
  func press(clicks: Int) {
    guard isConnected else { return }
    endPress()
    if notice != nil { notice = nil }
    if !hasKeys { hasKeys = true }
    run = clicks <= 1 ? 1 : run + 1
    guard isLocked || run.isMultiple(of: 2) else { return press = .moving(distance: 0) }
    press = .undecided(distance: 0)
    holdTimer = Task { [weak self, holdTime] in
      do { try await Task.sleep(for: holdTime) } catch { return }
      self?.hold()
    }
  }

  func drag(x: Double, y: Double) {
    switch press {
    case nil: return
    case .undecided(let old):
      let distance = old + hypot(x, y)
      press = .undecided(distance: distance)
      guard distance > Self.slightly else { return }
      hold()
    case .moving(let old):
      let distance = old + hypot(x, y)
      press = .moving(distance: distance)
      // The next press begins anew, however soon it comes. But a click may move a little.
      if distance > Self.slightly { run = 0 }
    case .holding: run = 0
    }
    send { $0.move(x: x, y: y) }
  }

  func lift() {
    if case .undecided = press { send { $0.tap() } }
    endPress()
  }

  /// Without a press. Goes to the phone only while locked.
  func move(x: Double, y: Double) { if isLocked { send { $0.move(x: x, y: y) } } }
  func press(_ button: PhoneButton) { send { $0.press(button) } }

  /// A wheel, unlike a trackpad, never says that it has stopped.
  func scroll(y: Double, isWheel: Bool = false) {
    guard isConnected else { return }
    isScrolling = true
    send { $0.scroll(y: y) }
    wheelTimer?.cancel()
    guard isWheel else { return }
    wheelTimer = Task { [weak self] in
      do { try await Task.sleep(for: Self.wheelPause) } catch { return }
      self?.endScroll()
    }
  }

  func endScroll() {
    wheelTimer?.cancel()
    guard isScrolling else { return }
    isScrolling = false
    send { $0.endScroll() }
  }

  private func hold() {
    guard case .undecided = press else { return }
    holdTimer?.cancel()
    press = .holding
    send { $0.hold() }
  }

  private func endPress() {
    endScroll()
    holdTimer?.cancel()
    if case .holding = press { send { $0.release() } }
    press = nil
  }

  // MARK: Keyboard

  func type(_ text: String, _ modifiers: KeyModifiers = []) { if hasKeys { send { $0.type(text, modifiers) } } }
  func key(_ key: PhoneKey, _ modifiers: KeyModifiers = []) { if hasKeys { send { $0.key(key, modifiers) } } }

  // MARK: Sending

  private func send(_ change: (inout PhoneInput) -> Void) {
    guard isConnected else { return }
    if sender == nil {
      senderNumber += 1
      let number = senderNumber
      sender = manager.controlSession(deviceID, onDoubt: { [weak self] in Task { await self?.doubt(number) } },
                                      onStop: { [weak self] reason in Task { await self?.stopped(reason, number) } })
    }
    sender?.add(change)
  }

  /// The phone connected anew, and what was sent just before may be lost.
  private func doubt(_ number: Int) { if number == senderNumber, sender != nil { doubt() } }
  func doubt() { notice = "\(deviceName) may not have got everything." }

  private func stopped(_ reason: StopReason, _ number: Int) {
    guard number == senderNumber, sender != nil else { return }
    sender = nil
    // The phone was told, or can't be.
    press = nil
    isScrolling = false
    stop()
    notice = reason == .notKeepingUp ? "\(deviceName) isn't keeping up." : "\(deviceName) didn't get everything. Try again."
  }
}
