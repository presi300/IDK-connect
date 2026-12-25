import Foundation

private let longestName = 255

/// A name for a file here, made from the one that a device gave. It never leaves the folder and never looks like another.
func receivedName(_ raw: String?) -> String {
  // A device may use either separator.
  let last = (raw ?? "").split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
  let scalars = last.unicodeScalars.filter { $0.properties.generalCategory != .control && !turnsText($0) }
  let visible = String(String.UnicodeScalarView(scalars)).replacing(":", with: "-")
  // A leading dot would hide it.
  let name = visible.drop { $0 == "." || $0.isWhitespace }.trimmingCharacters(in: .whitespaces)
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
  return stem + addition + end
}

/// Characters that change the direction of text can make an .exe look like a .jpg. Others here break lines.
private func turnsText(_ character: Unicode.Scalar) -> Bool {
  switch character.value {
  case 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069: true
  default: false
  }
}
