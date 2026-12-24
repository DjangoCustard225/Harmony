import Foundation
import Observation
import UIKit
import CryptoKit
import HarmonyCore

@MainActor
final class ArtistProfileStore {
    fileprivate struct Entry: Codable, Sendable {
        var profile: ArtistProfile?
        let fetched: Date
        let providerVersion: Int?
        /// When Apple Music was last asked for the photo.
        var photoChecked: Date?

        mutating func usePhoto(_ url: URL, name: String) {
            var changed = profile ?? ArtistProfile(name: name)
            changed.photoURL = url
            changed.photoCredit = .apple
            profile = changed
        }
        mutating func apply(_ photo: ApplePhoto, name: String) {
            guard photo != .unknown else { return }
            photoChecked = Date()
            if case .found(let url) = photo { usePhoto(url, name: name) }
        }
    }
    fileprivate enum ApplePhoto: Equatable {
        case found(URL)
        /// The artist has none, so Deezer's is used.
        case missing
        /// The lookup failed, or has to wait.
        case unknown
    }
    private static let providerVersion = 9
    /// What's known about one artist. Views only follow the artists they show, so a lookup that finishes
    /// doesn't update every photo on screen.
    @Observable
    final class Record {
        fileprivate var entry: Entry?
        fileprivate var ranking: Ranking?
        fileprivate var error: String?
        /// Goes up when a lookup was asked for again, so photos are loaded again too.
        fileprivate var revision = 0
        /// When a lookup last failed, so scrolling without a connection doesn't try again and again.
        @ObservationIgnored fileprivate var failed: Date?
        @ObservationIgnored fileprivate var photoFailed: Date?
    }
    private var records: [String: Record] = [:]
    /// When a photo last failed to download, by its URL.
    private var photoFailures: [URL: Date] = [:]
    private var photoKeys: [URL: String] = [:]
    private static let retryDelay: TimeInterval = 60
    /// Rankings by artist, kept beside the profiles so they also show offline.
    fileprivate struct Ranking: Codable, Sendable {
        let charts: ArtistCharts?
        let fetched: Date
    }
    private let client = ArtistProfileClient()
    private var tasks: [String: Task<ArtistProfile?, Never>] = [:]
    private var photoTasks: [String: Task<UIImage?, Never>] = [:]
    /// Artists waiting for their Apple Music photo, which can only be looked up a few at a time. The last
    /// ones asked for are likely still on screen, so they go first.
    private var waitingForPhoto: [String] = []
    private var findingPhotos: Task<Void, Never>?
    private let images = NSCache<NSString, UIImage>()
    private let directory: URL?
    /// Reading saved profiles, which happens off the main thread after launch.
    private var restoring: Task<Void, Never>?
    /// The latest write of Profiles.json; each one waits for the one before.
    private var persisting: Task<Void, Never>?
    private var persistScheduled = false

    init() {
        directory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("ArtistProfiles", isDirectory: true)
        // Several screens of an iPad's artist grid, so scrolling back shows photos at once.
        images.totalCostLimit = 96 * 1024 * 1024
        guard let directory else { return }
        restoring = Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { Self.restore(from: directory) }.value
            guard let self, let saved else { return }
            // What was fetched while the files were read is newer.
            for (key, entry) in saved.entries where record(key).entry == nil { record(key).entry = entry }
            for (key, ranking) in saved.rankings where record(key).ranking == nil { record(key).ranking = ranking }
            if saved.changed { persist() }
        }
    }
    /// Reads saved profiles, keeping only text and photos from music services. Photos that are
    /// dropped are deleted; `changed` says the file needs writing again.
    private nonisolated static func restore(from directory: URL)
        -> (entries: [String: Entry], rankings: [String: Ranking], changed: Bool)?
    {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Profiles.json")) else { return nil }
        guard let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            // Written by a build that saved profiles differently. It's only a cache, so start over.
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return nil
        }
        var changed = false
        let entries = saved.mapValues { entry in
            let allowed = entry.profile?.musicServiceSourcesOnly
            if allowed?.biography != entry.profile?.biography { changed = true }
            if let url = entry.profile?.photoURL, allowed?.photoURL != url {
                changed = true
                let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(key + ".image"))
            }
            return Entry(
                profile: allowed, fetched: entry.fetched, providerVersion: entry.providerVersion,
                photoChecked: entry.photoChecked)
        }
        let rankings = (try? Data(contentsOf: directory.appendingPathComponent("Charts.json"))).flatMap {
            try? JSONDecoder().decode([String: Ranking].self, from: $0)
        }
        return (entries, rankings ?? [:], changed)
    }
    /// Writes shortly, since each write holds every artist and scrolling a list looks up many.
    private func persist() {
        guard let directory, !persistScheduled else { return }
        persistScheduled = true
        let previous = persisting
        persisting = Task {
            await previous?.value
            try? await Task.sleep(for: .seconds(2))
            persistScheduled = false
            let entries = records.compactMapValues(\.entry), rankings = records.compactMapValues(\.ranking)
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(entries) {
                    try? data.write(to: directory.appendingPathComponent("Profiles.json"), options: .atomic)
                }
                if let data = try? JSONEncoder().encode(rankings) {
                    try? data.write(to: directory.appendingPathComponent("Charts.json"), options: .atomic)
                }
            }.value
        }
    }
    private func key(for artist: Artist) -> String { ArtistProfileClient.normalized(artist.name) }
    private func record(_ key: String) -> Record {
        if let record = records[key] { return record }
        let record = Record()
        records[key] = record
        return record
    }
    private func record(for artist: Artist) -> Record { record(key(for: artist)) }
    func cached(_ artist: Artist) -> ArtistProfile? { record(for: artist).entry?.profile }
    func error(_ artist: Artist) -> String? { record(for: artist).error }
    func revision(_ artist: Artist) -> Int { record(for: artist).revision }

    func load(_ artist: Artist, force: Bool = false) async -> ArtistProfile? {
        await restoring?.value
        let key = key(for: artist), record = record(key)
        guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { return nil }
        if !force, let entry = record.entry, entry.providerVersion == Self.providerVersion,
            Date().timeIntervalSince(entry.fetched) < Self.lifetime(of: entry)
        {
            if Self.needsPhoto(entry) { findPhotoLater(artist.name) }
            return entry.profile
        }
        if let task = tasks[key] { return await task.value }
        if !force, Self.isRecent(record.failed) { return record.entry?.profile }
        if record.error != nil { record.error = nil }
        let task = Task<ArtistProfile?, Never> { [weak self] in
            guard let self else { return nil }
            let asksApple = force || Self.needsPhoto(record.entry)
            async let apple = asksApple ? applePhoto(artist.name) : .unknown
            do {
                var profile = try await client.profile(name: artist.name)
                let photo = await apple, known = record.entry
                if profile?.isPartial == true, let known = known?.profile {
                    profile?.biography = known.biography
                    profile?.biographyCredit = known.biographyCredit
                }
                var entry = Entry(
                    profile: profile, fetched: Date(), providerVersion: Self.providerVersion,
                    photoChecked: known?.photoChecked)
                // Keeps the photo found before, rather than going back to Deezer's until the next search.
                if photo == .unknown, let known = known?.profile,
                    known.photoCredit?.name == ArtistProfileCredit.apple.name,
                    let url = known.photoURL
                {
                    entry.usePhoto(url, name: artist.name)
                }
                entry.apply(photo, name: artist.name)
                record.entry = entry
                record.failed = nil
                persist()
                if Self.needsPhoto(entry) { findPhotoLater(artist.name) }
                return entry.profile
            } catch {
                record.error = "Artist details couldn’t load. Check your connection and try again."
                record.failed = Date()
                return record.entry?.profile
            }
        }
        tasks[key] = task
        let result = await task.value
        tasks[key] = nil
        if force {
            if let url = result?.photoURL { photoFailures[url] = nil }
            record.revision += 1
        }
        return result
    }
    private static func needsPhoto(_ entry: Entry?) -> Bool {
        entry?.photoChecked.map { Date().timeIntervalSince($0) > 30 * 86400 } ?? true
    }

    /// Looks the photo up now, unless too many others were just looked up.
    private func applePhoto(_ name: String, waits: Bool = false) async -> ApplePhoto {
        do { return try await client.applePhoto(name: name, waits: waits).map(ApplePhoto.found) ?? .missing } catch {
            return .unknown
        }
    }

    private func findPhotoLater(_ name: String) {
        guard !waitingForPhoto.contains(name), !Self.isRecent(record(ArtistProfileClient.normalized(name)).photoFailed)
        else { return }
        waitingForPhoto.append(name)
        guard findingPhotos == nil else { return }
        findingPhotos = Task {
            while let name = waitingForPhoto.popLast() {
                guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { continue }
                let record = record(ArtistProfileClient.normalized(name))
                let photo = await applePhoto(name, waits: true)
                guard photo != .unknown else { record.photoFailed = Date(); continue }
                record.entry?.apply(photo, name: name)
                persist()
            }
            findingPhotos = nil
        }
    }

    /// A week, or a day when nothing was found. A profile whose biography failed to load is tried again
    /// after an hour.
    private static func lifetime(of entry: Entry) -> TimeInterval {
        guard let profile = entry.profile else { return 86400 }
        return profile.isPartial == true ? 3600 : 604800
    }
    private static func isRecent(_ failure: Date?) -> Bool {
        failure.map { Date().timeIntervalSince($0) < retryDelay } ?? false
    }

    func cachedCharts(_ artist: Artist) -> ArtistCharts? { record(for: artist).ranking?.charts }

    /// Fetches the artist's most played songs and similar artists, unless they're less than a week old.
    /// They're extras, so a failed lookup leaves what's there.
    func loadCharts(_ artist: Artist) async {
        await restoring?.value
        let record = record(for: artist)
        guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { return }
        if let saved = record.ranking, Date().timeIntervalSince(saved.fetched) < (saved.charts == nil ? 86400 : 604800)
        {
            return
        }
        do {
            record.ranking = Ranking(charts: try await client.charts(name: artist.name), fetched: Date())
            persist()
        } catch {}
    }

    private func photoKey(_ url: URL) -> String {
        if let key = photoKeys[url] { return key }
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        photoKeys[url] = key
        return key
    }
    /// A photo already in memory at `size`, for showing in a row's first frame.
    func cachedPhoto(_ profile: ArtistProfile, size: Int) -> UIImage? {
        guard let url = profile.photoURL else { return nil }
        return images.object(forKey: "\(photoKey(url)):\(size)" as NSString)
    }

    /// The artist's photo scaled to `size` pixels, so list rows don't decode full-size portraits.
    func photo(_ profile: ArtistProfile, size: Int = 1200) async -> UIImage? {
        guard let url = profile.photoURL else { return nil }
        let key = photoKey(url)
        let sizedKey = "\(key):\(size)"
        if let image = images.object(forKey: sizedKey as NSString) { return image }
        if let task = photoTasks[sizedKey] { return await task.value }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            let file = directory?.appendingPathComponent(key + ".image")
            var image: UIImage?
            if let file { image = await Self.savedPhoto(file, size: size) }
            if image == nil {
                guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false,
                    !Self.isRecent(photoFailures[url])
                else { return nil }
                image = await Self.downloadPhoto(url, to: file, size: size)
                photoFailures[url] = image == nil ? Date() : nil
            }
            guard let image else { return nil }
            images.setObject(
                image, forKey: sizedKey as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            return image
        }
        photoTasks[sizedKey] = task
        let result = await task.value
        photoTasks[sizedKey] = nil
        return result
    }

    /// A photo saved earlier. One that can't be read is downloaded again.
    @concurrent private static func savedPhoto(_ file: URL, size: Int) async -> UIImage? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return await scaled(data, size: size)
    }

    @concurrent private static func downloadPhoto(_ url: URL, to file: URL?, size: Int) async -> UIImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            data.count <= 16 * 1024 * 1024, let image = await scaled(data, size: size)
        else { return nil }
        if let file { try? data.write(to: file, options: .atomic) }
        return image
    }

    private nonisolated static func scaled(_ data: Data, size: Int) async -> UIImage? {
        guard let source = UIImage(data: data) else { return nil }
        return await source.byPreparingThumbnail(ofSize: CGSize(width: size, height: size)) ?? source
    }
}
