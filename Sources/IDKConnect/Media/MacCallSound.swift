import CoreAudio
import Foundation
import KDEConnectKit

/// Mutes this Mac's outputs. They are known by the ID that Core Audio keeps for them.
struct MacCallSound: CallSound {
  private static let noteKey = "mutedForCall"
  private static let system = AudioObjectID(kAudioObjectSystemObject)
  private static let mute = AudioProperty.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

  func current() async -> String? {
    guard let device: AudioObjectID = AudioProperty.read(AudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice), of: Self.system, kAudioObjectUnknown),
          device != kAudioObjectUnknown, AudioProperty.isSettable(Self.mute, of: device) else { return nil }
    return AudioProperty.text(AudioProperty.address(kAudioDevicePropertyDeviceUID), of: device)
  }

  func isMuted(_ output: String) async -> Bool? {
    guard let device = Self.device(output) else { return nil }
    return AudioProperty.read(Self.mute, of: device, UInt32(0)).map { $0 != 0 }
  }

  func setMuted(_ isMuted: Bool, _ output: String) async -> Bool {
    guard let device = Self.device(output) else { return false }
    return AudioProperty.write(UInt32(isMuted ? 1 : 0), to: Self.mute, of: device)
  }

  /// By any app, such as for a video call.
  func isMicrophoneInUse() async -> Bool {
    AudioProperty.list(AudioProperty.address(kAudioHardwarePropertyProcessObjectList), of: Self.system).contains { process in
      AudioProperty.read(AudioProperty.address(kAudioProcessPropertyIsRunningInput), of: process, UInt32(0)) == 1
    }
  }

  var outputsChanged: AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let listener = Listener { continuation.yield() }
      continuation.onTermination = { _ in listener.stop() }
    }
  }

  var note: String? { get async { UserDefaults.standard.string(forKey: Self.noteKey) } }

  func setNote(_ note: String?) async {
    UserDefaults.standard.set(note, forKey: Self.noteKey)
    // It must be saved before anything is muted.
    UserDefaults.standard.synchronize()
  }

  private static func device(_ uid: String) -> AudioObjectID? {
    AudioProperty.list(AudioProperty.address(kAudioHardwarePropertyDevices), of: system).first {
      AudioProperty.text(AudioProperty.address(kAudioDevicePropertyDeviceUID), of: $0) == uid
    }
  }

  /// Hears about devices that come and go. The block must be the same when stopping.
  private final class Listener: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "dev.idkconnect.outputs")
    private let block: AudioObjectPropertyListenerBlock

    init(_ changed: @escaping @Sendable () -> Void) {
      block = { _, _ in changed() }
      var address = AudioProperty.address(kAudioHardwarePropertyDevices)
      AudioObjectAddPropertyListenerBlock(MacCallSound.system, &address, Self.queue, block)
    }

    func stop() {
      var address = AudioProperty.address(kAudioHardwarePropertyDevices)
      AudioObjectRemovePropertyListenerBlock(MacCallSound.system, &address, Self.queue, block)
    }
  }
}
