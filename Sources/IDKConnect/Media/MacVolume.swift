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
  private static let defaultDevice = AudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
  private static let volume = AudioProperty.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
  private static let mute = AudioProperty.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

  // MARK: Volume

  /// A muted Mac has level 0.
  func level() async -> Int? {
    let device = Self.currentDevice()
    guard AudioProperty.isSettable(Self.volume, of: device), let volume: Float32 = AudioProperty.read(Self.volume, of: device, 0) else { return nil }
    let isMuted = (AudioProperty.read(Self.mute, of: device, UInt32(0)) ?? 0) != 0
    return isMuted ? 0 : Int((min(max(volume, 0), 1) * 100).rounded())
  }

  /// Also unmutes, unless `level` is 0.
  func set(_ level: Int) async {
    let device = Self.currentDevice()
    guard AudioProperty.isSettable(Self.volume, of: device) else { return }
    AudioProperty.write(Float32(min(max(level, 0), 100)) / 100, to: Self.volume, of: device)
    if level > 0, AudioProperty.isSettable(Self.mute, of: device), AudioProperty.read(Self.mute, of: device, UInt32(0)) == 1 {
      AudioProperty.write(UInt32(0), to: Self.mute, of: device)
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
    AudioProperty.read(defaultDevice, of: AudioObjectID(kAudioObjectSystemObject), AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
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
