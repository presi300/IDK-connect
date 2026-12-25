import AudioToolbox
import CoreAudio
import KDEConnectKit
import Synchronization

/// The volume of the current output, and of each. One object lives as long as the app.
final class MacVolume: VolumeControl, SoundOutputs {
  private struct State {
    var streams: [Int: AsyncStream<Void>.Continuation] = [:]
    var nextID = 0
    var isListening = false
    /// The devices we listen to.
    var devices: Set<AudioObjectID> = []
  }
  private let state = Mutex(State())
  private static let defaultDevice = AudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
  private static let allDevices = AudioProperty.address(kAudioHardwarePropertyDevices)
  private static let volume = AudioProperty.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
  private static let mute = AudioProperty.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

  // MARK: Volume

  /// A muted Mac has level 0.
  func level() async -> Int? { Self.level(of: Self.currentDevice()) }

  private static func level(of device: AudioObjectID) -> Int? {
    guard AudioProperty.isSettable(Self.volume, of: device), let volume: Float32 = AudioProperty.read(Self.volume, of: device, 0) else { return nil }
    let isMuted = (AudioProperty.read(Self.mute, of: device, UInt32(0)) ?? 0) != 0
    return isMuted ? 0 : Int((min(max(volume, 0), 1) * 100).rounded())
  }

  /// Also unmutes, unless `level` is 0.
  func set(_ level: Int) async { Self.set(level, of: Self.currentDevice()) }

  private static func set(_ level: Int, of device: AudioObjectID) {
    guard AudioProperty.isSettable(Self.volume, of: device) else { return }
    AudioProperty.write(Float32(min(max(level, 0), 100)) / 100, to: Self.volume, of: device)
    if level > 0, AudioProperty.isSettable(Self.mute, of: device), AudioProperty.read(Self.mute, of: device, UInt32(0)) == 1 {
      AudioProperty.write(UInt32(0), to: Self.mute, of: device)
    }
  }

  // MARK: Each output

  func outputs() async -> [SoundOutput] {
    let current = Self.currentDevice()
    return Self.outputDevices().compactMap { device in
      guard let id = AudioProperty.text(AudioProperty.address(kAudioDevicePropertyDeviceUID), of: device) else { return nil }
      let isMuted = AudioProperty.read(Self.mute, of: device, UInt32(0)) == 1
      let volume: Float32? = AudioProperty.isSettable(Self.volume, of: device) ? AudioProperty.read(Self.volume, of: device, 0) : nil
      return SoundOutput(id: id, name: AudioProperty.text(AudioProperty.address(kAudioObjectPropertyName), of: device) ?? "Output",
                         volume: volume.map { Int((min(max($0, 0), 1) * 100).rounded()) }, isMuted: isMuted, isDefault: device == current)
    }
  }

  func setVolume(_ volume: Int, of id: String) async { if let device = Self.device(id) { Self.set(volume, of: device) } }

  func setMuted(_ isMuted: Bool, _ id: String) async {
    guard let device = Self.device(id), AudioProperty.isSettable(Self.mute, of: device) else { return }
    AudioProperty.write(UInt32(isMuted ? 1 : 0), to: Self.mute, of: device)
  }

  func choose(_ id: String) async {
    guard let device = Self.device(id), device != Self.currentDevice() else { return }
    AudioProperty.write(device, to: Self.defaultDevice, of: AudioObjectID(kAudioObjectSystemObject))
  }

  /// Those that macOS offers as an output too.
  private static func outputDevices() -> [AudioObjectID] {
    AudioProperty.list(allDevices, of: AudioObjectID(kAudioObjectSystemObject)).filter { device in
      AudioProperty.read(AudioProperty.address(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyScopeOutput), of: device, UInt32(0)) == 1
        && AudioProperty.read(AudioProperty.address(kAudioDevicePropertyIsHidden), of: device, UInt32(0)) != 1
    }
  }

  private static func device(_ id: String) -> AudioObjectID? {
    outputDevices().first { AudioProperty.text(AudioProperty.address(kAudioDevicePropertyDeviceUID), of: $0) == id }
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
      for address in [Self.defaultDevice, Self.allDevices] { Self.listen(address, of: AudioObjectID(kAudioObjectSystemObject), for: self) }
      followDevices()
    }
    return stream
  }

  /// Core Audio calls this on a thread of its own.
  private static let changed: AudioObjectPropertyListenerProc = { object, _, _, context in
    guard let context else { return noErr }
    let volume = Unmanaged<MacVolume>.fromOpaque(context).takeUnretainedValue()
    if object == AudioObjectID(kAudioObjectSystemObject) { volume.followDevices() }
    volume.state.withLock { state in for stream in state.streams.values { stream.yield() } }
    return noErr
  }

  /// Listens to those that are there now.
  private func followDevices() {
    let new = Set(Self.outputDevices() + [Self.currentDevice()]).subtracting([AudioObjectID(kAudioObjectUnknown)])
    let old = state.withLock { state in
      defer { state.devices = new }
      return state.devices
    }
    for address in [Self.volume, Self.mute] {
      for device in old.subtracting(new) { Self.ignore(address, of: device, for: self) }
      for device in new.subtracting(old) { Self.listen(address, of: device, for: self) }
    }
  }

  deinit {
    let state = state.withLock { $0 }
    guard state.isListening else { return }
    for address in [Self.defaultDevice, Self.allDevices] { Self.ignore(address, of: AudioObjectID(kAudioObjectSystemObject), for: self) }
    for address in [Self.volume, Self.mute] { for device in state.devices { Self.ignore(address, of: device, for: self) } }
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
