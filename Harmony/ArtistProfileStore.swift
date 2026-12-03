import Foundation
import Observation
import UIKit
import CryptoKit
import HarmonyCore

@MainActor
@Observable
final class ArtistProfileStore {
    /// What's known about one artist: a photo from Apple Music and a bio from Wikipedia, each
    /// with when it was last looked up.
    private struct Entry: Codable, Sendable {
        var profile: ArtistProfile?
        var fetched: Date?
        var providerVersion: Int?
        var biography: ArtistBiography?
        var biographyFetched: Date?
    }
    private static let providerVersion = 7
    private var entries: [String: Entry] = [:]
    private var errors: [String: String] = [:]
    private(set) var revision = UUID()
    /// The Apple Music permission check, shared by every lookup waiting on it.
    @ObservationIgnored private var authorizing: Task<Bool, Never>?
    @ObservationIgnored private var tasks: [String: Task<ArtistProfile?, Never>] = [:]
    @ObservationIgnored private var biographyTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let wikipedia = WikipediaClient()
    @ObservationIgnored private var photoTasks: [String: Task<UIImage?, Never>] = [:]
    @ObservationIgnored private let images = NSCache<NSString, UIImage>()
    @ObservationIgnored private let directory: URL?
    /// Reading saved profiles, which happens off the main thread after launch.
    @ObservationIgnored private var restoring: Task<Void, Never>?
    /// The latest write of Profiles.json; each one waits for the one before.
    @ObservationIgnored private var persisting: Task<Void, Never>?

    init() {
        directory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("ArtistProfiles", isDirectory: true)
        images.totalCostLimit = 30 * 1024 * 1024
        guard let directory else { return }
        restoring = Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { Self.restore(from: directory) }.value
            guard let self, let saved else { return }
            // Profiles fetched while the file was read are newer.
            entries = saved.entries.merging(entries) { _, fetched in fetched }
            if saved.changed { persist() }
        }
    }
    /// Reads saved profiles, keeping only photos from Apple Music. Photos that are dropped are
    /// deleted; `changed` says the file needs writing again.
    private nonisolated static func restore(from directory: URL) -> (entries: [String: Entry], changed: Bool)? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Profiles.json")),
            let saved = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return nil }
        var changed = false
        let entries = saved.mapValues { saved in
            var entry = saved
            entry.profile = saved.profile?.supportedSourcesOnly
            if let url = saved.profile?.photoURL, entry.profile?.photoURL != url {
                changed = true
                let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(key + ".image"))
            }
            return entry
        }
        return (entries, changed)
    }
    private func persist() {
        guard let directory else { return }
        let entries = entries, previous = persisting
        persisting = Task {
            await previous?.value
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(entries) {
                    try? data.write(to: directory.appendingPathComponent("Profiles.json"), options: .atomic)
                }
            }.value
        }
    }
    private func key(for artist: Artist) -> String { ArtistProfileText.normalized(artist.name) }
    func cached(_ artist: Artist) -> ArtistProfile? { entries[key(for: artist)]?.profile }
    func error(_ artist: Artist) -> String? { errors[key(for: artist)] }
    func biography(_ artist: Artist) -> ArtistBiography? { entries[key(for: artist)]?.biography }
    private var enabled: Bool { UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false }
    private static let loadError = "Artist details couldn’t load. Check your connection and try again."

    /// Looks up the artist's Wikipedia bio. Only artist pages ask, so scrolling a list of artists
    /// sends nothing to Wikipedia.
    func loadBiography(_ artist: Artist, force: Bool = false) async {
        await restoring?.value
        guard enabled else { return }
        let key = key(for: artist)
        if !force, let entry = entries[key], let fetched = entry.biographyFetched,
            Date().timeIntervalSince(fetched) < (entry.biography == nil ? 86400 : 604800)
        {
            return
        }
        if let task = biographyTasks[key] { return await task.value }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let biography = try await wikipedia.biography(for: artist.name)
                var entry = entries[key] ?? Entry()
                entry.biography = biography
                entry.biographyFetched = Date()
                entries[key] = entry
                persist()
            } catch {
                if entries[key]?.biography == nil { errors[key] = Self.loadError }
            }
        }
        biographyTasks[key] = task
        await task.value
        biographyTasks[key] = nil
    }

    func load(_ artist: Artist, force: Bool = false) async -> ArtistProfile? {
        await restoring?.value
        let key = key(for: artist)
        guard enabled else { return nil }
        if !force, let entry = entries[key], let fetched = entry.fetched, entry.providerVersion == Self.providerVersion,
            Date().timeIntervalSince(fetched) < (entry.profile == nil ? 86400 : 604800)
        {
            return entry.profile
        }
        if let task = tasks[key] { return await task.value }
        // Without Apple Music access there is nothing to show, and nothing is cached so the
        // details appear once access is allowed in Settings.
        let authorizing = authorizing ?? Task { await AppleMusicArtists.authorize() }
        self.authorizing = authorizing
        let allowed = await authorizing.value
        if self.authorizing == authorizing { self.authorizing = nil }
        guard allowed else { return nil }
        if let task = tasks[key] { return await task.value }
        errors[key] = nil
        let task = Task<ArtistProfile?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let profile = try await AppleMusicArtists.profile(named: artist.name)
                var entry = entries[key] ?? Entry()
                entry.profile = profile
                entry.fetched = Date()
                entry.providerVersion = Self.providerVersion
                entries[key] = entry
                persist()
                return profile
            } catch {
                errors[key] = Self.loadError
                return entries[key]?.profile
            }
        }
        tasks[key] = task
        let result = await task.value
        tasks[key] = nil
        if force { revision = UUID() }
        return result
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
                guard let (downloaded, response) = try? await URLSession.shared.data(for: request),
                    let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                    downloaded.count <= 16 * 1024 * 1024, UIImage(data: downloaded) != nil
                else { return nil }
                data = downloaded
                if let file { try? data.write(to: file, options: .atomic) }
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
