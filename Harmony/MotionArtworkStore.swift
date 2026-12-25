import CryptoKit
import HarmonyCore
import MediaPlayer
import Observation
import UIKit

/// The moving cover of the album that's playing, for the player and the Lock Screen. Most albums have none, so
/// everything that shows one falls back to the album's own cover.
@MainActor
@Observable
final class MotionArtworkStore {
    static let enabledKey = "motionArtworkEnabled"

    struct Clip: Equatable, Sendable {
        let source: AlbumMotion.Clip
        /// The first frame, for the system to show until the clip plays.
        let still: UIImage
    }
    struct Cover: Equatable {
        fileprivate let album: String
        let square: Clip?
        let tall: Clip?
    }
    private(set) var cover: Cover?
    /// Tells the player to publish the song again, now with its moving cover.
    @ObservationIgnored var onChange: () -> Void = {}

    private struct Entry: Codable, Sendable {
        let motion: AlbumMotion?
        let checked: Date
        var isFresh: Bool { Date().timeIntervalSince(checked) < (motion == nil ? 7 : 60) * 86400 }
    }
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private var album: String?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var downloads: [URL: Task<URL?, Never>] = [:]
    private let client: ArtistProfileClient
    /// The system may empty it when space runs low.
    private let folder = URL.cachesDirectory.appendingPathComponent("MotionArtwork", isDirectory: true)
    /// About 40 clips.
    private nonisolated static let sizeLimit = 300 * 1024 * 1024
    private nonisolated static let clipLimit = 60 * 1024 * 1024

    init(client: ArtistProfileClient) {
        self.client = client
        let folder = folder
        restoring = Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { () -> [String: Entry]? in
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return (try? Data(contentsOf: Self.index(in: folder))).flatMap {
                    try? JSONDecoder().decode([String: Entry].self, from: $0)
                }
            }.value
            if let saved { self?.entries = saved }
        }
    }

    private nonisolated static func index(in folder: URL) -> URL { folder.appendingPathComponent("Albums.json") }
    private static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool != false }

    // MARK: Following the player

    /// Finds the song's moving cover, unless it's from the same album as the last one. Called before the song is
    /// published to the Lock Screen.
    func follow(_ song: Song?) {
        let name = song?.album ?? "", artist = song?.albumArtist ?? song?.artist ?? ""
        let key = [artist, name].map(ArtistProfileClient.normalized).joined(separator: "\n")
        let album = Self.isEnabled && !name.isEmpty && !artist.isEmpty ? key : nil
        guard album != self.album else { return }
        self.album = album
        search?.cancel()
        search = nil
        if cover != nil { cover = nil }
        guard let album else { return }
        search = Task {
            await restoring?.value
            guard let motion = await motion(of: name, by: artist, key: album), !Task.isCancelled else { return }
            async let square = clip(motion.square)
            async let tall = clip(motion.tall)
            let found = await Cover(album: album, square: square, tall: tall)
            guard !Task.isCancelled, found.square != nil || found.tall != nil else { return }
            cover = found
            onChange()
        }
    }

    private func motion(of name: String, by artist: String, key: String) async -> AlbumMotion? {
        if let entry = entries[key], entry.isFresh { return entry.motion }
        // Skipping through songs doesn't look every album up.
        guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return nil }
        do {
            let motion = try await client.motion(album: name, artist: artist)
            entries[key] = Entry(motion: motion, checked: Date())
            save()
            return motion
        } catch {
            // Without a connection, what was found long ago still does.
            return entries[key]?.motion
        }
    }

    private func save() {
        let entries = entries, file = Self.index(in: folder)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
        }
    }

    // MARK: Files

    private func clip(_ source: AlbumMotion.Clip?) async -> Clip? {
        guard let source else { return nil }
        let file = file(for: source.still, type: "jpg")
        return await Self.still(source.still, saved: file).map { Clip(source: source, still: $0) }
    }

    private func file(for address: URL, type: String) -> URL {
        let name = SHA256.hash(data: Data(address.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension(type)
    }

    /// The clip's video on this device, downloaded only once something shows it.
    func video(of clip: Clip) async -> URL? {
        let source = clip.source, file = file(for: source.sizes, type: "mp4")
        if let download = downloads[source.sizes] { return await download.value }
        let client = client
        let download = Task { await Self.video(source, saved: file, client: client) }
        downloads[source.sizes] = download
        let video = await download.value
        downloads[source.sizes] = nil
        return video
    }

    @concurrent private static func still(_ address: URL, saved file: URL) async -> UIImage? {
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            return await image.byPreparingForDisplay() ?? image
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request(address)), isFine(response),
            let image = UIImage(data: data)
        else { return nil }
        try? data.write(to: file, options: .atomic)
        return await image.byPreparingForDisplay() ?? image
    }

    @concurrent private static func video(
        _ clip: AlbumMotion.Clip, saved file: URL, client: ArtistProfileClient
    ) async -> URL? {
        let files = FileManager.default
        if files.fileExists(atPath: file.path) {
            // The ones not played for longest are the first to go.
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        guard let address = try? await client.file(of: clip),
            let (download, response) = try? await URLSession.shared.download(for: request(address))
        else { return nil }
        defer { try? files.removeItem(at: download) }
        let size = (try? download.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard isFine(response), size > 0, size <= clipLimit else { return nil }
        makeRoom(for: size, in: file.deletingLastPathComponent())
        do {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: download, to: file)
            // The Lock Screen plays it too.
            try files.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .modificationDate: Date()],
                ofItemAtPath: file.path)
        } catch { return files.fileExists(atPath: file.path) ? file : nil }
        return file
    }

    private nonisolated static func makeRoom(for size: Int, in folder: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let videos =
            ((try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "mp4" }
            .compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0) } }
            .sorted { ($0.1.contentModificationDate ?? .distantPast) < ($1.1.contentModificationDate ?? .distantPast) }
        var total = videos.reduce(size) { $0 + ($1.1.fileSize ?? 0) }
        for (url, values) in videos where total > sizeLimit {
            try? FileManager.default.removeItem(at: url)
            total -= values.fileSize ?? 0
        }
    }

    private nonisolated static func request(_ address: URL) -> URLRequest {
        var request = URLRequest(url: address)
        request.timeoutInterval = 25
        // Not in Low Data Mode.
        request.allowsConstrainedNetworkAccess = false
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private nonisolated static func isFine(_ response: URLResponse) -> Bool {
        (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
    }

    // MARK: Lock Screen

    /// The cover in the shapes this device's Lock Screen shows. The system asks for the video when someone looks.
    var nowPlayingInfo: [String: Any] {
        guard let cover else { return [:] }
        var info: [String: Any] = [:]
        for (key, clip) in [
            (MPNowPlayingInfoProperty1x1AnimatedArtwork, cover.square),
            (MPNowPlayingInfoProperty3x4AnimatedArtwork, cover.tall),
        ] {
            guard let clip, MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(key) else { continue }
            info[key] = Self.artwork(clip) { [weak self] in await self?.video(of: clip) }
        }
        return info
    }

    /// Made outside the main actor, since the system calls its handlers on a queue of its own.
    private nonisolated static func artwork(
        _ clip: Clip, video: @escaping @Sendable () async -> URL?
    ) -> MPMediaItemAnimatedArtwork {
        let still = clip.still
        return MPMediaItemAnimatedArtwork(
            artworkID: clip.source.sizes.absoluteString, previewImageRequestHandler: { _ in still },
            videoAssetFileURLRequestHandler: { _ in await video() })
    }
}
