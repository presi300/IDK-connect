import AppKit

/// The icons of the phone's apps, each read from disk once.
@MainActor final class IconImages {
  static let shared = IconImages()
  private let images = NSCache<NSURL, NSImage>()
  /// For tests: how often a row was drawn, and how often a file was read.
  private(set) var lookups = 0
  private(set) var loads = 0

  init() { images.countLimit = 200 }

  func image(for url: URL) -> NSImage? {
    lookups += 1
    if let image = images.object(forKey: url as NSURL) { return image }
    loads += 1
    guard let image = NSImage(contentsOf: url) else { return nil }
    images.setObject(image, forKey: url as NSURL)
    return image
  }
}
