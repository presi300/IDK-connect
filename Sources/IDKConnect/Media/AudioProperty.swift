import CoreAudio

/// Reads and changes what Core Audio knows.
enum AudioProperty {
  static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  static func isSettable(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> Bool {
    var address = address, isSettable = DarwinBoolean(false)
    return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &isSettable) == noErr && isSettable.boolValue
  }

  static func read<Value: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, _ initial: Value) -> Value? {
    var address = address, value = initial, size = UInt32(MemoryLayout<Value>.size)
    guard AudioObjectHasProperty(object, &address), AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
  }

  /// Returns whether it worked.
  @discardableResult
  static func write<Value: BitwiseCopyable>(_ value: Value, to address: AudioObjectPropertyAddress, of object: AudioObjectID) -> Bool {
    var address = address, value = value
    return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value) == noErr
  }

  static func text(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> String? {
    var address = address, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), value: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value?.takeRetainedValue() as String?
  }

  static func list(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> [AudioObjectID] {
    var address = address, size = UInt32(0)
    guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var objects = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects) == noErr else { return [] }
    // There may be fewer by now.
    return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }
}
