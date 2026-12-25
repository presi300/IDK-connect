import AudioToolbox
import CoreAudio
import KDEConnectKit
import Synchronization

/// The volume of the current output. One object lives as long as the app.
final class MacVolume: VolumeControl {
  private struct State {
    var streams: [Int: AsyncStream<Void>.Continuation] = [:]
    var nextID = 0
    var isListening = false
    /// The device we listen to.
    var device = AudioObjectID(kAudioObjectUnknown)
  }
  private let state = Mutex(State())
  private static let defaultDevice = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
  private static let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
  private static let mute = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

  private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  // MARK: Volume

  /// A muted Mac has level 0.
  func level() async -> Int? {
    let device = Self.currentDevice()
    guard Self.isSettable(Self.volume, of: device), let volume: Float32 = Self.read(Self.volume, of: device, 0) else { return nil }
    let isMuted = (Self.read(Self.mute, of: device, UInt32(0)) ?? 0) != 0
    return isMuted ? 0 : Int((min(max(volume, 0), 1) * 100).rounded())
  }

  /// Also unmutes, unless `level` is 0.
  func set(_ level: Int) async {
    let device = Self.currentDevice()
    guard Self.isSettable(Self.volume, of: device) else { return }
    Self.write(Float32(min(max(level, 0), 100)) / 100, to: Self.volume, of: device)
    if level > 0, Self.isSettable(Self.mute, of: device), Self.read(Self.mute, of: device, UInt32(0)) == 1 {
      Self.write(UInt32(0), to: Self.mute, of: device)
    }
  }

  // MARK: Changes

  var changes: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let (id, mustStart) = state.withLock { state in
      state.nextID += 1
      state.streams[state.nextID] = continuation
      defer { state.isListening = true }
      return (state.nextID, !state.isListening)
    }
    continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.streams.removeValue(forKey: id) } }
    if mustStart {
      Self.listen(Self.defaultDevice, of: AudioObjectID(kAudioObjectSystemObject), for: self)
      followDevice()
    }
    return stream
  }

  /// Core Audio calls this on a thread of its own.
  private static let changed: AudioObjectPropertyListenerProc = { object, _, _, context in
    guard let context else { return noErr }
    let volume = Unmanaged<MacVolume>.fromOpaque(context).takeUnretainedValue()
    if object == AudioObjectID(kAudioObjectSystemObject) { volume.followDevice() }
    volume.state.withLock { state in for stream in state.streams.values { stream.yield() } }
    return noErr
  }

  /// Moves the listeners to the current output.
  private func followDevice() {
    let new = Self.currentDevice()
    let old = state.withLock { state in
      defer { state.device = new }
      return state.device
    }
    guard new != old else { return }
    for address in [Self.volume, Self.mute] {
      if old != kAudioObjectUnknown { Self.ignore(address, of: old, for: self) }
      if new != kAudioObjectUnknown { Self.listen(address, of: new, for: self) }
    }
  }

  deinit {
    let state = state.withLock { $0 }
    guard state.isListening else { return }
    Self.ignore(Self.defaultDevice, of: AudioObjectID(kAudioObjectSystemObject), for: self)
    for address in [Self.volume, Self.mute] where state.device != kAudioObjectUnknown { Self.ignore(address, of: state.device, for: self) }
  }

  // MARK: Core Audio

  private static func currentDevice() -> AudioObjectID {
    read(defaultDevice, of: AudioObjectID(kAudioObjectSystemObject), AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
  }

  private static func isSettable(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> Bool {
    var address = address, isSettable = DarwinBoolean(false)
    return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &isSettable) == noErr && isSettable.boolValue
  }

  private static func read<Value: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, _ initial: Value) -> Value? {
    var address = address, value = initial, size = UInt32(MemoryLayout<Value>.size)
    guard AudioObjectHasProperty(object, &address), AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
  }

  private static func write<Value: BitwiseCopyable>(_ value: Value, to address: AudioObjectPropertyAddress, of object: AudioObjectID) {
    var address = address, value = value
    AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value)
  }

  private static func listen(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, for owner: MacVolume) {
    var address = address
    AudioObjectAddPropertyListener(object, &address, changed, Unmanaged.passUnretained(owner).toOpaque())
  }

  private static func ignore(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, for owner: MacVolume) {
    var address = address
    AudioObjectRemovePropertyListener(object, &address, changed, Unmanaged.passUnretained(owner).toOpaque())
  }
}
