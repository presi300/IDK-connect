import Foundation

/// The device's contacts, for finding names and pictures. Only in memory.
public struct ContactBook: Sendable {
  static let most = 10_000
  private struct Entry: Sendable { let id, number: String }

  private var cards: [String: ContactCard] = [:]
  /// By the end of the number, which is the same with and without a country code.
  private var index: [String: [Entry]] = [:]
  public var count: Int { cards.count }

  public init() {}

  /// Replaces what was known.
  public mutating func set(_ new: [String: ContactCard]) {
    cards = new.count <= Self.most ? new : Dictionary(uniqueKeysWithValues: new.sorted { $0.key < $1.key }.prefix(Self.most).map { ($0.key, $0.value) })
    index = [:]
    for (id, card) in cards { for number in card.numbers { index[Self.end(number), default: []].append(Entry(id: id, number: number)) } }
  }

  private static func end(_ number: String) -> String { String(PhoneNumber.plain(number).suffix(7)) }
  private func matches(_ number: String) -> [ContactCard] {
    (index[Self.end(number)] ?? []).filter { PhoneNumber.isSame($0.number, number) }.compactMap { cards[$0.id] }
  }

  /// nil also if it could be one of several people.
  public func name(for number: String) -> String? {
    let names = Set(matches(number).map(\.name))
    return names.count == 1 ? names.first : nil
  }
  public func picture(for number: String) -> [UInt8]? { name(for: number) == nil ? nil : matches(number).lazy.compactMap(\.picture).first }

  /// By name, then number.
  public func search(_ text: String) -> [(name: String, number: String)] {
    let text = text.trimmingCharacters(in: .whitespaces), digits = PhoneNumber.canBeWrittenTo(text) ? PhoneNumber.plain(text) : nil
    let found = cards.values.flatMap { card -> [(name: String, number: String)] in
      let isNamed = text.isEmpty || card.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      return card.numbers.filter { number in isNamed || digits.map { PhoneNumber.plain(number).contains($0) } == true }.map { (card.name, $0) }
    }
    return Array(found.sorted { ($0.name.lowercased(), $0.number) < ($1.name.lowercased(), $1.number) }.prefix(50))
  }
}
