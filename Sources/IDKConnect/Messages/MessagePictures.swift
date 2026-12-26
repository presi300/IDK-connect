import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Pictures that someone sent. Only what is common is decoded, and never larger than needed.
enum MessagePictures {
  private static let kinds: Set<String> = [UTType.jpeg, .png, .gif, .heic, .heif, .webP].map(\.identifier).reduce(into: []) { $0.insert($1) }
  /// More than any camera makes. A small file can claim to be huge.
  private static let mostPixels = 500_000_000

  /// nil if it isn't one of them, whatever the device calls it.
  static func image(_ data: [UInt8], longestSide: Int) -> NSImage? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(Data(data) as CFData, options), let kind = CGImageSourceGetType(source) as String?, kinds.contains(kind),
          let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
          let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= mostPixels / height,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longestSide, max(width, height)),
          ] as CFDictionary) else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
  }

  /// The device's own name for it says nothing to the user.
  static func fileName(kind: String, date: Date, zone: TimeZone = .current) -> String {
    let format = DateFormatter()
    (format.locale, format.timeZone, format.dateFormat) = (Locale(identifier: "en_US_POSIX"), zone, "yyyy-MM-dd 'at' HH.mm")
    let type = UTType(mimeType: kind == "image/jpg" ? "image/jpeg" : kind)
    let ending = type == .jpeg ? "jpg" : type?.preferredFilenameExtension
    return "\(MessageText.kind(kind)) \(format.string(from: date))" + (ending.map { ".\($0)" } ?? "")
  }
}
