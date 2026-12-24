import UIKit
import ImageIO
import HarmonyCore

@MainActor
final class ArtworkCache {
    private let cache = NSCache<NSString, UIImage>()
    private var tasks: [String: Task<UIImage?, Never>] = [:]
    private var generation = UUID()
    init() {
        // About a hundred album covers and several screens of song rows, so going back to a page shows
        // them at once. The system empties the cache itself when memory runs short.
        cache.totalCostLimit = 160 * 1024 * 1024
        cache.countLimit = 600
    }
    func cachedImage(id: String, size: Int) -> UIImage? {
        cache.object(forKey: key(id: id, size: size) as NSString)
    }

    func image(id: String, library: LocalMusicLibrary, size: Int = 600) async -> UIImage? {
        let key = key(id: id, size: size)
        if let image = cache.object(forKey: key as NSString) { return image }
        if let task = tasks[key] { return await task.value }
        let generation = generation
        let url = library.artworkURL(id)
        let task = Task<UIImage?, Never> {
            guard let url else { return nil }
            return await Task.detached(priority: .userInitiated) { Self.thumbnail(of: url, size: size) }.value
        }
        tasks[key] = task
        let result = await task.value
        guard self.generation == generation, !task.isCancelled else { return nil }
        tasks[key] = nil
        if let result {
            let cost =
                result.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(result.size.width * result.size.height * 4)
            cache.setObject(result, forKey: key as NSString, cost: cost)
        }
        return result
    }

    /// Reads and decodes the cover at no more than `size` pixels a side. ImageIO scales while it
    /// decodes, so a large embedded cover is never held at full size, and nothing is left to decode
    /// when the image is first drawn.
    private nonisolated static func thumbnail(of url: URL, size: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    private func key(id: String, size: Int) -> String {
        "\(id):\(size)"
    }

    func clear() {
        generation = UUID()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        cache.removeAllObjects()
    }
}
