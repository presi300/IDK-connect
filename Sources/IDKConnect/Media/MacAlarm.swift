import AudioToolbox
import AVFoundation
import CoreAudio

/// Makes a sound that can be heard from another room.
@MainActor protocol Alarm {
  func start()
  func stop()
}

/// Rings on the built-in speakers, since headphones could be on someone's ears, or in another room.
@MainActor final class MacAlarm: Alarm {
  private static let loud: Float32 = 0.8
  private static let volume = AudioProperty.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
  private static let mute = AudioProperty.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
  private var player: AVAudioPlayer?
  /// What to put back.
  private var before: (speakers: AudioObjectID, volume: Float32?, isMuted: Bool)?

  func start() {
    guard player == nil, let player = try? AVAudioPlayer(contentsOf: URL(filePath: "/System/Library/Sounds/Glass.aiff")) else { return }
    if let speakers = Self.speakers() {
      player.currentDevice = AudioProperty.text(AudioProperty.address(kAudioDevicePropertyDeviceUID), of: speakers)
      raise(speakers)
    }
    player.numberOfLoops = -1
    player.play()
    self.player = player
  }

  func stop() {
    player?.stop()
    player = nil
    guard let before else { return }
    self.before = nil
    // Unless the user has changed it since.
    if let volume = before.volume, let now: Float32 = AudioProperty.read(Self.volume, of: before.speakers, 0), abs(now - Self.loud) < 0.02 {
      AudioProperty.write(volume, to: Self.volume, of: before.speakers)
    }
    if before.isMuted { AudioProperty.write(UInt32(1), to: Self.mute, of: before.speakers) }
  }

  private func raise(_ speakers: AudioObjectID) {
    let volume: Float32? = AudioProperty.isSettable(Self.volume, of: speakers) ? AudioProperty.read(Self.volume, of: speakers, 0) : nil
    let isMuted = AudioProperty.isSettable(Self.mute, of: speakers) && AudioProperty.read(Self.mute, of: speakers, UInt32(0)) == 1
    let isQuiet = volume.map { $0 < Self.loud } ?? false
    before = (speakers, isQuiet ? volume : nil, isMuted)
    if isQuiet { AudioProperty.write(Self.loud, to: Self.volume, of: speakers) }
    if isMuted { AudioProperty.write(UInt32(0), to: Self.mute, of: speakers) }
  }

  /// nil if this Mac has none. Then it rings wherever sound goes now, and as loud as that is.
  static func speakers() -> AudioObjectID? {
    AudioProperty.list(AudioProperty.address(kAudioHardwarePropertyDevices), of: AudioObjectID(kAudioObjectSystemObject)).first { device in
      // Headphones in the socket count as built in too, but have another source.
      AudioProperty.read(AudioProperty.address(kAudioDevicePropertyTransportType), of: device, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn
        && AudioProperty.read(AudioProperty.address(kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput), of: device, UInt32(0)) == 0x6973_706B // ispk
    }
  }
}
