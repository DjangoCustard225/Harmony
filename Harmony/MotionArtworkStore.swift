import CryptoKit
import HarmonyCore
import MediaPlayer
import Observation
import SwiftUI
import UIKit

/// The moving cover of the album that's playing, for the player and the Lock Screen. Most albums have none, so
/// everything that shows one falls back to the album's own cover. Apple Music's page for an album also has its
/// description and release date, so they're looked up and kept together.
@MainActor
@Observable
final class MotionArtworkStore {
    static let enabledKey = "motionArtworkEnabled"

    struct Clip: Equatable, Sendable {
        let source: AlbumMotion.Clip
        /// The first frame, for the system to show until the clip plays.
        let still: UIImage
        /// For a page that the clip fades into.
        let page: Color?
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
        let page: AlbumPage
        /// Renamed whenever more can be found, so every album is looked up again.
        let saved: Date
        /// Since when the library doesn't have the album.
        var unused: Date?
        var isFresh: Bool { Date().timeIntervalSince(saved) < (page.motion == nil ? 7 : 60) * 86400 }
    }
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private var album: String?
    @ObservationIgnored private var upcoming: AlbumName?
    @ObservationIgnored private var search: Task<Void, Never>?
    /// The album looked up ahead of time.
    @ObservationIgnored private var prepared: String?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// The last few covers looked up ahead of time, to show without a delay.
    @ObservationIgnored private var known: [Cover] = []
    /// The last one made.
    @ObservationIgnored private var preview: Clip?
    @ObservationIgnored private var lookups: [String: Task<AlbumPage?, Never>] = [:]
    @ObservationIgnored private var downloads: [URL: Task<URL?, Never>] = [:]
    private let client: ArtistProfileClient
    /// The album that's being looked up ahead of time.
    @ObservationIgnored private var ahead: String?
    /// Whether something was looked up ahead of time that isn't written yet.
    @ObservationIgnored private var hasUnsaved = false
    /// Whether the saved albums could be read. Without them there's no telling which files are still needed.
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private lazy var writer = FileWriter(Self.index(in: folder))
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
            guard let self, let saved else { return }
            entries = saved
            isRestored = true
        }
    }

    private nonisolated static func index(in folder: URL) -> URL { folder.file("Albums.json") }
    private static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool != false }

    // MARK: Following the player

    /// Finds the song's moving cover, unless it's from the same album as the last one, and then gets the next
    /// song's ready. Called as soon as the song changes, and before the song is published to the Lock Screen.
    func follow(_ song: Song?, next: Song? = nil) {
        let album = Self.withCover(song)
        upcoming = Self.withCover(next)
        guard album?.key != self.album else {
            prepareNext()
            return
        }
        self.album = album?.key
        search?.cancel()
        search = nil
        preparing?.cancel()
        prepared = nil
        let known = known.first { $0.album == album?.key }
        if cover != known { cover = known }
        guard let album else { return }
        search = Task {
            await restoring?.value
            let found = if let known { known } else { await find(album, afterSkips: true) }
            guard !Task.isCancelled else { return }
            if let found, known == nil {
                cover = found
                onChange()
            }
            search = nil
            prepareNext()
            await fetch(found)
        }
    }

    /// Looks an album up when its page opens, which may show the moving cover and is likely to be played next.
    @discardableResult func expect(_ song: Song?) async -> Cover? {
        guard let album = Self.withCover(song) else { return nil }
        if let found = cached(song) { return found }
        await restoring?.value
        let found = await find(album)
        if album.key != self.album { remember(found) }
        return found
    }

    /// A cover that's ready to show right away.
    func cached(_ song: Song?) -> Cover? {
        guard let key = Self.withCover(song)?.key else { return nil }
        return cover?.album == key ? cover : known.first { $0.album == key }
    }

    /// Whether the album has a tall cover that only has to be read.
    func hasTall(_ song: Song?) -> Bool {
        Self.withCover(song).flatMap { entries[$0.key]?.page.motion?.tall }.map {
            FileManager.default.fileExists(atPath: file(for: $0.still, type: "small.jpg").path)
        } ?? false
    }

    /// A small picture of the album's tall cover, to show from a page's first frame until the sharp one is read.
    func preview(_ song: Song?) -> Clip? {
        guard let source = Self.withCover(song).flatMap({ entries[$0.key]?.page.motion?.tall }) else { return nil }
        if let preview, preview.source == source { return preview }
        guard let still = UIImage(contentsOfFile: file(for: source.still, type: "small.jpg").path) else { return nil }
        let found = Clip(source: source, still: still, page: CoverColor.page(from: still, lowerHalf: true))
        preview = found
        return found
    }

    // MARK: Album pages

    /// What Apple Music says about the song's album.
    func page(for song: Song?) async -> AlbumPage? {
        guard let album = song.flatMap(AlbumName.init) else { return nil }
        await restoring?.value
        return await page(of: album)
    }

    /// The same, if it's ready to show right away.
    func knownPage(for song: Song?) -> AlbumPage? {
        song.flatMap(AlbumName.init).flatMap { entries[$0.key]?.page }
    }

    // MARK: Looking up

    private func remember(_ cover: Cover?) {
        guard let cover else { return }
        known = known.filter { $0.album != cover.album }.suffix(3) + [cover]
    }

    /// Gets the clip this device shows before the player opens. Over mobile data that's only its address.
    private func fetch(_ cover: Cover?) async {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        guard let clip = isPad ? cover?.square : cover?.tall ?? cover?.square else { return }
        _ = await video(of: clip, ahead: true)
    }

    /// Looks up the next album, so its cover is there as soon as it plays.
    private func prepareNext() {
        guard search == nil, let next = upcoming, next.key != album, next.key != prepared else { return }
        prepared = next.key
        preparing?.cancel()
        preparing = Task {
            await restoring?.value
            let found = await find(next, afterSkips: true)
            remember(found)
            await fetch(found)
        }
    }

    /// The song's album, unless moving covers are turned off.
    private static func withCover(_ song: Song?) -> AlbumName? { isEnabled ? song.flatMap(AlbumName.init) : nil }

    private func find(_ album: AlbumName, afterSkips: Bool = false) async -> Cover? {
        guard let motion = await page(of: album, afterSkips: afterSkips)?.motion, !Task.isCancelled else { return nil }
        async let square = clip(motion.square)
        async let tall = clip(motion.tall, keepsPreview: true)
        let found = await Cover(album: album.key, square: square, tall: tall)
        return found.square != nil || found.tall != nil ? found : nil
    }

    /// With `afterSkips` it waits a moment first, so skipping through songs doesn't look every album up.
    private func page(of album: AlbumName, afterSkips: Bool = false) async -> AlbumPage? {
        if let entry = entries[album.key] {
            // What was found long ago shows right away. What's found now is there the next time. While skipping
            // through songs that's one at a time.
            if !entry.isFresh, !afterSkips || lookups.isEmpty { lookUp(album) }
            return entry.page
        }
        if afterSkips, lookups[album.key] == nil {
            guard (try? await Task.sleep(for: .seconds(0.4))) != nil else { return nil }
        }
        let wasAhead = ahead == album.key
        if let page = await lookUp(album).value { return page }
        // Those give up without Wi-Fi, which isn't good enough for an album that's shown.
        return wasAhead && !Task.isCancelled ? await lookUp(album).value : nil
    }

    @discardableResult private func lookUp(_ album: AlbumName) -> Task<AlbumPage?, Never> {
        let key = album.key
        if let lookup = lookups[key] { return lookup }
        let known = entries[key]?.page
        let lookup = Task { () -> AlbumPage? in
            defer { lookups[key] = nil }
            guard let page = try? await client.album(album.name, artist: album.artist, known: known) else {
                return known
            }
            entries[key] = Entry(page: page, saved: Date())
            if ArtistProfileClient.isAhead { hasUnsaved = true } else { write() }
            return page
        }
        lookups[key] = lookup
        return lookup
    }

    private func write() {
        hasUnsaved = false
        writer.write { self.entries }
    }

    // MARK: Ahead of time

    /// Whether someone waits for a lookup.
    var isBusy: Bool { !lookups.isEmpty || !downloads.isEmpty }

    /// Whether an album has been looked up, however long ago.
    func isKnown(_ album: AlbumName) -> Bool { entries[album.key] != nil }

    /// Looks an album up for when its page opens. Of its moving cover only the first picture is downloaded, since the
    /// videos are large. False if that didn't work.
    func lookUpAhead(_ album: AlbumName) async -> Bool {
        await restoring?.value
        guard !isKnown(album) else { return true }
        ahead = album.key
        _ = await lookUp(album).value
        ahead = nil
        guard let page = entries[album.key]?.page else { return false }
        guard Self.isEnabled, let tall = page.motion?.tall else { return true }
        return await clip(tall, keepsPreview: true) != nil
    }

    /// Writes what was looked up ahead of time.
    func save() { if hasUnsaved { write() } }

    // MARK: Clearing

    /// Clears what's saved about albums that have been gone from the library for a while. `keys` are the ones in it.
    func tidy(keeping keys: Set<String>) async {
        await restoring?.value
        guard isRestored else { return }
        var changed = false
        for (key, entry) in entries {
            switch SavedInfoReview(unusedSince: entry.unused, isNeeded: keys.contains(key)) {
            case .keep(let since):
                guard since != entry.unused else { continue }
                entries[key]?.unused = since
            case .clear: entries[key] = nil
            }
            changed = true
        }
        if changed { write() }
        await Self.removeFiles(from: folder, except: entries.values.compactMap(\.page.motion))
    }

    /// Also removes files of covers an album no longer has.
    @concurrent private static func removeFiles(from folder: URL, except covers: [AlbumMotion]) async {
        let clips = covers.flatMap { [$0.square, $0.tall] }.compactMap(\.self)
        let kept = clips.flatMap { clip in
            let still = name(of: clip.still)
            return ["\(still).jpg", "\(still).small.jpg", "\(name(of: clip.sizes)).mp4"]
        }
        folder.removeFiles(ofType: ["jpg", "mp4"], except: Set(kept))
    }

    // MARK: Files

    private func clip(_ source: AlbumMotion.Clip?, keepsPreview: Bool = false) async -> Clip? {
        guard let source else { return nil }
        let file = file(for: source.still, type: "jpg")
        guard let still = await Self.still(source.still, saved: file) else { return nil }
        if keepsPreview { await Self.savePreview(of: still, to: self.file(for: source.still, type: "small.jpg")) }
        return Clip(source: source, still: still, page: await Self.page(from: still))
    }

    private func file(for address: URL, type: String) -> URL {
        folder.file("\(Self.name(of: address)).\(type)")
    }

    private nonisolated static func name(of address: URL) -> String {
        SHA256.hash(data: Data(address.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The clip's video on this device. Over mobile data it's downloaded only once something shows it, not `ahead`.
    func video(of clip: Clip, ahead: Bool = false) async -> URL? {
        let source = clip.source, file = file(for: source.sizes, type: "mp4")
        if let download = downloads[source.sizes] {
            // One that waited for Wi-Fi has nothing to give.
            if let video = await download.value { return video }
            if ahead { return nil }
        }
        let client = client
        let download = Task { await Self.video(source, saved: file, client: client, ahead: ahead) }
        downloads[source.sizes] = download
        let video = await download.value
        downloads[source.sizes] = nil
        return video
    }

    @concurrent private static func page(from still: UIImage) async -> Color? {
        CoverColor.page(from: still, lowerHalf: true)
    }

    @concurrent private static func savePreview(of still: UIImage, to file: URL) async {
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let size = CGSize(width: 240, height: 320)
        try? still.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)?.write(to: file, options: .atomic)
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
        _ clip: AlbumMotion.Clip, saved file: URL, client: ArtistProfileClient, ahead: Bool
    ) async -> URL? {
        let files = FileManager.default
        if files.fileExists(atPath: file.path) {
            // The ones not played for longest are the first to go.
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        guard let address = try? await client.file(of: clip),
            let (download, response) = try? await URLSession.shared.download(for: request(address, ahead: ahead))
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

    private nonisolated static func request(_ address: URL, ahead: Bool = false) -> URLRequest {
        var request = URLRequest(url: address)
        request.timeoutInterval = 25
        // Not in Low Data Mode.
        request.allowsConstrainedNetworkAccess = false
        request.allowsExpensiveNetworkAccess = !ahead
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        request.yieldIfAhead()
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
