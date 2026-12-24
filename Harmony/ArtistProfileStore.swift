import Foundation
import Observation
import UIKit
import CryptoKit
import HarmonyCore

@MainActor
final class ArtistProfileStore {
    fileprivate struct Entry: Codable, Sendable {
        let profile: ArtistProfile?
        let fetched: Date
        let providerVersion: Int?
    }
    private static let providerVersion = 8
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
            return Entry(profile: allowed, fetched: entry.fetched, providerVersion: entry.providerVersion)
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
            return entry.profile
        }
        if let task = tasks[key] { return await task.value }
        if !force, Self.isRecent(record.failed) { return record.entry?.profile }
        if record.error != nil { record.error = nil }
        let task = Task<ArtistProfile?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                var profile = try await client.profile(name: artist.name)
                if profile?.isPartial == true, let known = record.entry?.profile {
                    profile?.biography = known.biography
                    profile?.biographyCredit = known.biographyCredit
                }
                record.entry = Entry(profile: profile, fetched: Date(), providerVersion: Self.providerVersion)
                record.failed = nil
                persist()
                return profile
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
