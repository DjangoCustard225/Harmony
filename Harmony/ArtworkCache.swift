import UIKit
import ImageIO
import HarmonyCore

/// Cover images, from memory first, then from the library's saved covers.
@MainActor
final class ArtworkCache {
    private let cache = NSCache<NSString, UIImage>()
    /// Covers being read, with a token for each caller still waiting. A read nobody is waiting for
    /// any more, such as for a row scrolled off screen, is cancelled so visible covers load first.
    private var loads: [String: (task: Task<UIImage?, Never>, waiters: Set<UUID>)] = [:]
    private var generation = UUID()
    /// The mini player's cover. The player grows out of it, even if the system has just emptied the cache.
    private var playing: (key: String, image: UIImage)?
    init() {
        // About a hundred album covers and several screens of song rows, so going back to a page shows
        // them at once. The system empties the cache itself when memory runs short.
        cache.totalCostLimit = 160 * 1024 * 1024
        cache.countLimit = 600
    }
    func cachedImage(id: String, size: Int) -> UIImage? {
        let key = key(id: id, size: size)
        guard let image = cache.object(forKey: key as NSString) else {
            return playing?.key == key ? playing?.image : nil
        }
        if size == MiniPlayer.artworkPixels { playing = (key, image) }
        return image
    }

    func image(id: String, library: LocalMusicLibrary, size: Int = 600) async -> UIImage? {
        let key = key(id: id, size: size)
        if let image = cache.object(forKey: key as NSString) { return image }
        guard !Task.isCancelled else { return nil }
        let generation = generation
        let task: Task<UIImage?, Never>
        if let load = loads[key] {
            task = load.task
        } else {
            guard let url = library.artworkURL(id) else { return nil }
            task = Task { await Self.thumbnail(of: url, size: size) }
            loads[key] = (task, [])
        }
        let token = UUID()
        loads[key]?.waiters.insert(token)
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(token, key: key, task: task) }
        }
        // Checked before releasing: the last caller to release cancels the finished task.
        let usable = self.generation == generation && !task.isCancelled
        release(token, key: key, task: task)
        guard usable, let result else { return nil }
        let cost = result.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(result.size.width * result.size.height * 4)
        cache.setObject(result, forKey: key as NSString, cost: cost)
        if size == MiniPlayer.artworkPixels { playing = (key, result) }
        return result
    }

    /// Stops waiting for a read. Calling it twice for one caller does nothing more.
    private func release(_ token: UUID, key: String, task: Task<UIImage?, Never>) {
        guard var load = loads[key], load.task == task else { return }
        load.waiters.remove(token)
        if load.waiters.isEmpty {
            // Finished reads are cached by now; unfinished ones nobody wants are stopped.
            task.cancel()
            loads[key] = nil
        } else {
            loads[key] = load
        }
    }

    /// Reads and decodes the cover at no more than `size` pixels a side. ImageIO scales while it
    /// decodes, so a large embedded cover is never held at full size, and nothing is left to decode
    /// when the image is first drawn.
    @concurrent private static func thumbnail(of url: URL, size: Int) async -> UIImage? {
        guard !Task.isCancelled,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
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
        loads.values.forEach { $0.task.cancel() }
        loads.removeAll()
        cache.removeAllObjects()
        playing = nil
    }
}
