/// Phone numbers as people and phones write them.
public enum PhoneNumber {
  /// Whether both reach the same person, as far as that can be told. Only good for showing names, never for choosing whom to write to.
  public static func isSame(_ a: String, _ b: String) -> Bool {
    let a = plain(a), b = plain(b)
    if a == b { return !a.isEmpty }
    // One with a country code, the other as it is dialled inside that country.
    guard a.hasPrefix("+") != b.hasPrefix("+") else { return false }
    let (long, short) = a.hasPrefix("+") ? (a.dropFirst(), b) : (b.dropFirst(), a)
    let local = short.hasPrefix("0") ? short.dropFirst() : Substring(short)
    // Whole numbers are that short in some countries.
    let end = min(9, local.count)
    return end >= 8 && long.count > local.count && isDigits(long) && isDigits(local) && long.suffix(end) == local.suffix(end)
  }

  /// Whether it is written the same, apart from blanks and signs.
  public static func isEqual(_ a: String, _ b: String) -> Bool { !plain(a).isEmpty && plain(a) == plain(b) }

  public static func canBeWrittenTo(_ text: String) -> Bool {
    text.contains(where: isDigit) && text.allSatisfy { isDigit($0) || "+-().*# \u{A0}".contains($0) }
  }

  /// Digits with a "+" if it has a country code. What isn't a number stays as it is.
  static func plain(_ text: String) -> String {
    guard canBeWrittenTo(text) else { return text }
    let digits = text.filter { !"-(). \u{A0}".contains($0) }
    return digits.hasPrefix("00") ? "+" + digits.dropFirst(2) : digits
  }

  private static func isDigit(_ character: Character) -> Bool { character >= "0" && character <= "9" }
  private static func isDigits(_ text: Substring) -> Bool { text.allSatisfy(isDigit) }
}
