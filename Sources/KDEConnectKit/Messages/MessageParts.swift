/// How many SMS a text is sent as. Each may cost.
public enum MessageParts {
  private static let plain = Set("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà".unicodeScalars)
  /// These take the room of two.
  private static let double = Set("^{}\\[~]|€".unicodeScalars)

  public static func count(_ text: String) -> Int {
    var size = 0
    for letter in text.unicodeScalars {
      if plain.contains(letter) { size += 1 } else if double.contains(letter) { size += 2 } else { return parts(text.utf16.count, alone: 70, each: 67) }
    }
    return parts(size, alone: 160, each: 153)
  }
  private static func parts(_ size: Int, alone: Int, each: Int) -> Int { size == 0 ? 0 : size <= alone ? 1 : (size + each - 1) / each }
}
