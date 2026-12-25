import Foundation

/// Preferences that are never written to disk.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private var values: [String: Any] = [:]

  init() { super.init(suiteName: nil)! }

  override func object(forKey key: String) -> Any? { values[key] }
  override func string(forKey key: String) -> String? { values[key] as? String }
  override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
  override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
  override func set(_ value: Any?, forKey key: String) { values[key] = value }
  override func set(_ value: Bool, forKey key: String) { values[key] = value }
  override func removeObject(forKey key: String) { values[key] = nil }
}
