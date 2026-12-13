import AppKit

/// Bounded cache of file/app icons so SwiftUI view bodies do not repeatedly query
/// `NSWorkspace.shared.icon(forFile:)` on every redraw or filter pass.
@MainActor
final class IconCache {
    static let shared = IconCache()

    private let cache: NSCache<NSString, NSImage>

    init(countLimit: Int = 256) {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = countLimit
        self.cache = cache
    }

    func icon(forFile path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(image, forKey: key)
        return image
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
