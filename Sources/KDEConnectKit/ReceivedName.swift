import Foundation

private let longestName = 255

/// A name for a file here, made from the one that a device gave. It never leaves the folder and never looks like another.
func receivedName(_ raw: String?) -> String {
  // Scalars, not characters: an accent after a slash makes the two another character, but it is still a slash on the disk.
  // A device may use either separator.
  let isSeparator = { (scalar: Unicode.Scalar) in scalar == "/" || scalar == "\\" }
  var last = (raw ?? "").unicodeScalars[...]
  while let end = last.last, isSeparator(end) { last.removeLast() }
  if let separator = last.lastIndex(where: isSeparator) { last = last[last.index(after: separator)...] }
  // Shortening takes long for something as absurd as a megabyte. The end has the extension.
  if last.count > 1000 { last = (String.UnicodeScalarView(last.prefix(500)) + last.suffix(500))[...] }
  let visible = last.filter { $0.properties.generalCategory != .control && !turnsText($0) }.map { $0 == ":" ? "-" : $0 }
  // A leading dot would hide it.
  let shown = visible.drop { $0 == "." || $0.properties.isWhitespace }
  let name = String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespaces)
  return name.isEmpty ? "File" : fitting(name.precomposedStringWithCanonicalMapping, "")
}

/// "photo 2.jpg", for when there is a photo.jpg already.
func numbered(_ name: String, _ number: Int) -> String { fitting(name, " \(number)") }

/// Shortens what is before the extension, if necessary, and puts `addition` there.
private func fitting(_ name: String, _ addition: String) -> String {
  var stem = name[...], end = name[name.endIndex...]
  if let dot = name.lastIndex(of: "."), dot != name.startIndex, (2...16).contains(name[dot...].utf8.count), !name[dot...].contains(" ") {
    let isPacked = name[..<dot].hasSuffix(".tar") && name[..<dot].count > 4
    let start = isPacked ? name.index(dot, offsetBy: -4) : dot
    (stem, end) = (name[..<start], name[start...])
  }
  while stem.utf8.count + addition.utf8.count + end.utf8.count > longestName { stem = stem.dropLast() }
  // One character can be longer than all that is allowed.
  if stem.isEmpty { stem = "File" }
  return stem + addition + end
}

/// Characters that change the direction of text can make an .exe look like a .jpg. Others here break lines.
private func turnsText(_ character: Unicode.Scalar) -> Bool {
  switch character.value {
  case 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069: true
  default: false
  }
}
