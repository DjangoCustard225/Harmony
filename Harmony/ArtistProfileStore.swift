import Foundation
import Observation
import UIKit
import CryptoKit
import HarmonyCore

@MainActor
@Observable
final class ArtistProfileStore {
    private struct Entry: Codable, Sendable {
        let profile: ArtistProfile?
        let fetched: Date
        let providerVersion: Int?
    }
    private static let providerVersion = 8
    private var entries: [String: Entry] = [:]
    private var errors: [String: String] = [:]
    /// When a lookup last failed, so scrolling without a connection doesn't try every artist again and again.
    @ObservationIgnored private var failures: [String: Date] = [:]
    private static let retryDelay: TimeInterval = 60
    /// Rankings by artist, kept beside the profiles so they also show offline.
    private struct Ranking: Codable, Sendable {
        let charts: ArtistCharts?
        let fetched: Date
    }
    private var rankings: [String: Ranking] = [:]
    private(set) var revision = UUID()
    @ObservationIgnored private let client = ArtistProfileClient()
    @ObservationIgnored private var tasks: [String: Task<ArtistProfile?, Never>] = [:]
    @ObservationIgnored private var photoTasks: [String: Task<UIImage?, Never>] = [:]
    @ObservationIgnored private let images = NSCache<NSString, UIImage>()
    @ObservationIgnored private let directory: URL?
    /// Reading saved profiles, which happens off the main thread after launch.
    @ObservationIgnored private var restoring: Task<Void, Never>?
    /// The latest write of Profiles.json; each one waits for the one before.
    @ObservationIgnored private var persisting: Task<Void, Never>?
    @ObservationIgnored private var persistScheduled = false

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
            entries = saved.entries.merging(entries) { _, fetched in fetched }
            rankings = saved.rankings.merging(rankings) { _, fetched in fetched }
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
            let entries = entries, rankings = rankings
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
    func cached(_ artist: Artist) -> ArtistProfile? { entries[key(for: artist)]?.profile }
    func error(_ artist: Artist) -> String? { errors[key(for: artist)] }

    func load(_ artist: Artist, force: Bool = false) async -> ArtistProfile? {
        await restoring?.value
        let key = key(for: artist)
        guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { return nil }
        if !force, let entry = entries[key], entry.providerVersion == Self.providerVersion,
            Date().timeIntervalSince(entry.fetched) < (entry.profile == nil ? 86400 : 604800)
        {
            return entry.profile
        }
        if let task = tasks[key] { return await task.value }
        if !force, let failed = failures[key], Date().timeIntervalSince(failed) < Self.retryDelay {
            return entries[key]?.profile
        }
        errors[key] = nil
        let task = Task<ArtistProfile?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let profile = try await client.profile(name: artist.name)
                entries[key] = Entry(profile: profile, fetched: Date(), providerVersion: Self.providerVersion)
                failures[key] = nil
                persist()
                return profile
            } catch {
                errors[key] = "Artist details couldn’t load. Check your connection and try again."
                failures[key] = Date()
                return entries[key]?.profile
            }
        }
        tasks[key] = task
        let result = await task.value
        tasks[key] = nil
        if force { revision = UUID() }
        return result
    }

    func cachedCharts(_ artist: Artist) -> ArtistCharts? { rankings[key(for: artist)]?.charts }

    /// Fetches the artist's most played songs and similar artists, unless they're less than a week old.
    /// They're extras, so a failed lookup leaves what's there.
    func loadCharts(_ artist: Artist) async {
        await restoring?.value
        let key = key(for: artist)
        guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { return }
        if let saved = rankings[key], Date().timeIntervalSince(saved.fetched) < (saved.charts == nil ? 86400 : 604800) {
            return
        }
        do {
            rankings[key] = Ranking(charts: try await client.charts(name: artist.name), fetched: Date())
            persist()
        } catch {}
    }

    private func photoKey(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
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
            let data: Data
            let saved: Data? =
                if let file {
                    await Task.detached(priority: .userInitiated) { try? Data(contentsOf: file) }.value
                } else { nil }
            if let saved {
                data = saved
            } else {
                guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false else { return nil }
                var request = URLRequest(url: url)
                request.timeoutInterval = 20
                request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
                guard let (downloaded, response) = try? await URLSession.shared.data(for: request),
                    let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                    downloaded.count <= 16 * 1024 * 1024, UIImage(data: downloaded) != nil
                else { return nil }
                data = downloaded
                if let file {
                    await Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }.value
                }
            }
            guard let source = UIImage(data: data) else { return nil }
            let image = await source.byPreparingThumbnail(ofSize: CGSize(width: size, height: size)) ?? source
            images.setObject(
                image, forKey: sizedKey as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            return image
        }
        photoTasks[sizedKey] = task
        let result = await task.value
        photoTasks[sizedKey] = nil
        return result
    }
}
