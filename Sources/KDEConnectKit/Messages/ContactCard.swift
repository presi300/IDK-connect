import Foundation

/// What is needed from a contact's vCard: a name, numbers, a picture.
public struct ContactCard: Sendable, Equatable {
  static let largestPicture = 1_048_576
  public let name: String
  public let numbers: [String]
  public let picture: [UInt8]?

  /// nil if it has no name or no number. Knows versions 2.1, 3.0 and 4.0.
  public init?(_ text: String) {
    var full: String?, parts: String?, numbers: [String] = [], picture: [UInt8]?
    for field in Self.fields(text) {
      switch field.name {
      case "FN": full = full ?? field.text
      case "N": parts = parts ?? Self.joined(field)
      case "TEL":
        let number = field.text.hasPrefix("tel:") ? String(field.text.dropFirst(4)) : field.text
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, !numbers.contains(trimmed) { numbers.append(trimmed) }
      case "PHOTO": picture = picture ?? Self.picture(field)
      default: break
      }
    }
    let names = [full, parts].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
    guard let name = names.first(where: { !$0.isEmpty }), !numbers.isEmpty else { return nil }
    (self.name, self.numbers, self.picture) = (name, numbers, picture)
  }

  private struct Field {
    var name = "", parameters: [String] = [], value = ""
    func has(_ words: String...) -> Bool { parameters.contains { words.contains($0) } }

    var text: String {
      if has("QUOTED-PRINTABLE", "ENCODING=QUOTED-PRINTABLE") { return decoded }
      return Self.withoutEscapes(value)
    }
    var decoded: String {
      var bytes: [UInt8] = [], rest = Array(value.utf8)[...]
      while let byte = rest.popFirst() {
        if byte == UInt8(ascii: "="), rest.count >= 2, let one = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
          bytes.append(one)
          rest = rest.dropFirst(2)
        } else { bytes.append(byte) }
      }
      if let charset = parameters.first(where: { $0.hasPrefix("CHARSET=") })?.dropFirst(8), charset != "UTF-8" {
        let encoding = CFStringConvertIANACharSetNameToEncoding(String(charset) as CFString)
        if encoding != kCFStringEncodingInvalidId, let text = String(data: Data(bytes), encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) { return text }
      }
      return String(decoding: bytes, as: UTF8.self)
    }
    static func withoutEscapes(_ text: String) -> String {
      guard text.contains("\\") else { return text }
      var result = "", isEscaped = false
      for character in text {
        if isEscaped { result.append(character == "n" || character == "N" ? "\n" : character); isEscaped = false }
        else if character == "\\" { isEscaped = true } else { result.append(character) }
      }
      return result
    }
  }

  private static func fields(_ text: String) -> [Field] {
    var fields: [Field] = [], isOpen = false
    for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      if isOpen, !fields.isEmpty {
        // In 2.1, "=" at the end means that the text goes on.
        fields[fields.count - 1].value += line
      } else if line.first == " " || line.first == "\t" {
        guard !fields.isEmpty else { continue }
        fields[fields.count - 1].value += line.dropFirst()
      } else if let field = field(line) { fields.append(field) } else { continue }
      isOpen = false
      if let last = fields.last, last.has("QUOTED-PRINTABLE", "ENCODING=QUOTED-PRINTABLE"), last.value.hasSuffix("=") {
        fields[fields.count - 1].value.removeLast()
        isOpen = true
      }
    }
    return fields
  }

  private static func field(_ line: Substring) -> Field? {
    var isQuoted = false
    guard let end = line.firstIndex(where: { if $0 == "\"" { isQuoted.toggle() }; return $0 == ":" && !isQuoted }) else { return nil }
    var parts = line[..<end].split(separator: ";", omittingEmptySubsequences: false).map { $0.uppercased() }
    guard !parts.isEmpty else { return nil }
    let name = parts.removeFirst()
    // Some put a group in front, as in "item1.TEL".
    return Field(name: name.split(separator: ".").last.map(String.init) ?? name, parameters: parts, value: String(line[line.index(after: end)...]))
  }

  /// "Family;Given;…", in the order of speaking.
  private static func joined(_ field: Field) -> String {
    let raw = field.has("QUOTED-PRINTABLE", "ENCODING=QUOTED-PRINTABLE") ? field.decoded : field.value
    let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map { Field.withoutEscapes(String($0)) }
    return [1, 2, 0].filter { $0 < parts.count && !parts[$0].isEmpty }.map { parts[$0] }.joined(separator: " ")
  }

  private static func picture(_ field: Field) -> [UInt8]? {
    var text = Substring(field.value)
    if text.hasPrefix("data:"), let start = text.range(of: ";base64,") { text = text[start.upperBound...] }
    else if !field.has("BASE64", "ENCODING=BASE64", "ENCODING=B") { return nil }
    guard text.utf8.count <= largestPicture * 4 / 3 + 100_000, let data = Data(base64Encoded: text.filter { !$0.isWhitespace }),
          !data.isEmpty, data.count <= largestPicture else { return nil }
    return Array(data)
  }
}
