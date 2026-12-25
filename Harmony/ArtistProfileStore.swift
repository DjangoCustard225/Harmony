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
        /// When Apple Music was last asked for the pictures.
        var picturesChecked: Date?

        /// Apple's photo replaces Deezer's, which stays if there's none.
        mutating func use(_ pictures: ArtistProfileClient.ApplePictures, name: String) {
            guard pictures != .init() || profile != nil else { return }
            var changed = profile ?? ArtistProfile(name: name)
            if let photo = pictures.photo {
                changed.photoURL = photo
                changed.photoColor = pictures.photoColor
                changed.photoCredit = .apple
            }
            changed.logoURL = pictures.logo
            profile = changed
        }
    }
    private static let providerVersion = 9
    /// What's known about one artist. Views only follow the artists they show, so a lookup that finishes
    /// doesn't update every photo on screen.
    @Observable
    final class Record {
        fileprivate var entry: Entry?
        fileprivate var ranking: Ranking?
        fileprivate var error: String?
        /// The colour at the photo's edges if it came without one, and the photo that was taken from.
        fileprivate var edge: PageColor?
        @ObservationIgnored fileprivate var edgeSource: URL?
        fileprivate var logo: UIImage?
        /// The lettering's own colour, unless it's white or has several.
        fileprivate var logoColor: PageColor?
        @ObservationIgnored fileprivate var logoSource: URL?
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
    private let client: ArtistProfileClient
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

    init(client: ArtistProfileClient) {
        self.client = client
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
                picturesChecked: entry.picturesChecked)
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
    /// Whether the artist has a photo to show, even if it's still loading.
    func hasPhoto(_ artist: Artist) -> Bool {
        Self.isEnabled && cached(artist)?.photoURL != nil
    }
    /// Whether there's no photo to come, so far as is known.
    func lacksPhoto(_ artist: Artist) -> Bool {
        let record = record(for: artist)
        return !hasPhoto(artist) && (record.entry != nil || record.error != nil || !Self.isEnabled)
    }
    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false
    }
    /// Colours for the artist's page.
    func look(_ artist: Artist) -> AppTheme? {
        let record = record(for: artist)
        guard hasPhoto(artist),
            let color = record.entry?.profile?.photoColor.flatMap(PageColor.init(hex:)) ?? record.edge
        else { return nil }
        return AppTheme(page: color.page, buttons: record.logoColor?.button)
    }
    /// The artist's own lettering, for showing in place of the name on a dark page.
    func logo(_ artist: Artist) -> UIImage? { hasPhoto(artist) ? record(for: artist).logo : nil }
    /// Whether the lettering is known but still has to load.
    func awaitsLogo(_ artist: Artist) -> Bool {
        let record = record(for: artist)
        return hasPhoto(artist) && record.entry?.profile?.logoURL.map { $0 != record.logoSource } ?? false
    }
    func error(_ artist: Artist) -> String? { record(for: artist).error }
    func revision(_ artist: Artist) -> Int { record(for: artist).revision }

    func load(_ artist: Artist, force: Bool = false) async -> ArtistProfile? {
        await restoring?.value
        let key = key(for: artist), record = record(key)
        guard Self.isEnabled else { return nil }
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
            async let apple = asksApple ? applePictures(artist.name) : nil
            do {
                var profile = try await client.profile(name: artist.name)
                let pictures = await apple, known = record.entry
                if profile?.isPartial == true, let known = known?.profile {
                    profile?.biography = known.biography
                    profile?.biographyCredit = known.biographyCredit
                }
                var entry = Entry(
                    profile: profile, fetched: Date(), providerVersion: Self.providerVersion,
                    picturesChecked: pictures == nil ? known?.picturesChecked : Date())
                if let pictures {
                    entry.use(pictures, name: artist.name)
                } else if let known = known?.profile {
                    // Keeps the pictures found before, rather than going back to Deezer's until the next search.
                    let isApple = known.photoCredit?.name == ArtistProfileCredit.apple.name
                    entry.use(
                        .init(
                            photo: isApple ? known.photoURL : nil, photoColor: known.photoColor, logo: known.logoURL),
                        name: artist.name)
                }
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
        entry?.picturesChecked.map { Date().timeIntervalSince($0) > 30 * 86400 } ?? true
    }

    /// Looks the pictures up now, unless too many others were just looked up. Nil if that failed or has to wait.
    private func applePictures(_ name: String, waits: Bool = false) async -> ArtistProfileClient.ApplePictures? {
        try? await client.applePictures(name: name, waits: waits)
    }

    private func findPhotoLater(_ name: String) {
        guard !waitingForPhoto.contains(name), !Self.isRecent(record(ArtistProfileClient.normalized(name)).photoFailed)
        else { return }
        waitingForPhoto.append(name)
        guard findingPhotos == nil else { return }
        findingPhotos = Task {
            while let name = waitingForPhoto.popLast() {
                guard Self.isEnabled else { continue }
                let record = record(ArtistProfileClient.normalized(name))
                guard let pictures = await applePictures(name, waits: true) else {
                    record.photoFailed = Date()
                    continue
                }
                record.entry?.use(pictures, name: name)
                record.entry?.picturesChecked = Date()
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
        guard Self.isEnabled else { return }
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
    /// The saved square is enough for everything but the band across an iPad, which Apple Music crops around
    /// the faces.
    private static func address(of profile: ArtistProfile, size: Int) -> URL? {
        guard let url = profile.photoURL, size == bandPixels, url.lastPathComponent == "1200x1200cc.jpg" else {
            return profile.photoURL
        }
        return url.deletingLastPathComponent().appendingPathComponent("\(size)x\(size * 483 / 1000)va.jpg")
    }
    /// The size to ask for a photo that goes across an iPad.
    nonisolated static let bandPixels = 2400

    /// A photo already in memory at `size`, for showing in a row's first frame.
    func cachedPhoto(_ profile: ArtistProfile, size: Int) -> UIImage? {
        guard let url = Self.address(of: profile, size: size) else { return nil }
        return images.object(forKey: "\(photoKey(url)):\(size)" as NSString)
    }

    /// The artist's photo scaled to `size` pixels, so list rows don't decode full-size portraits.
    func photo(_ profile: ArtistProfile, size: Int = 1200) async -> UIImage? {
        guard let url = Self.address(of: profile, size: size) else { return nil }
        let key = photoKey(url)
        let sizedKey = "\(key):\(size)"
        if let image = images.object(forKey: sizedKey as NSString) { return image }
        if let task = photoTasks[sizedKey] { return await task.value }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            let file = directory?.file(key + ".image")
            var image: UIImage?
            if let file { image = await Self.savedPhoto(file, size: size) }
            if image == nil {
                guard Self.isEnabled,
                    !Self.isRecent(photoFailures[url])
                else { return nil }
                image = await Self.downloadPhoto(url, to: file, size: size)
                photoFailures[url] = image == nil ? Date() : nil
            }
            guard let image else { return nil }
            let record = record(ArtistProfileClient.normalized(profile.name))
            if profile.photoColor == nil, record.edgeSource != profile.photoURL,
                let edge = await CoverColor.edge(of: image)
            {
                record.edgeSource = profile.photoURL
                record.edge = edge
            }
            images.setObject(
                image, forKey: sizedKey as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            return image
        }
        photoTasks[sizedKey] = task
        let result = await task.value
        photoTasks[sizedKey] = nil
        return result
    }

    /// Loads the artist's lettering, if they have any.
    func loadLogo(_ artist: Artist) async {
        let record = record(for: artist)
        guard hasPhoto(artist), let url = record.entry?.profile?.logoURL, record.logoSource != url
        else { return }
        let file = directory?.file(photoKey(url) + ".image")
        var image: UIImage?
        if let file { image = await Self.savedPhoto(file, size: nil) }
        if image == nil { image = await Self.downloadPhoto(url, to: file, size: nil) }
        guard !Task.isCancelled else { return }
        // Dark lettering couldn't be read on the page.
        let lettering = await image?.lettering()
        record.logoSource = url
        record.logoColor = lettering?.color
        record.logo = lettering == nil ? nil : image
    }

    /// A photo saved earlier. One that can't be read is downloaded again.
    @concurrent private static func savedPhoto(_ file: URL, size: Int?) async -> UIImage? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return await scaled(data, size: size)
    }

    @concurrent private static func downloadPhoto(_ url: URL, to file: URL?, size: Int?) async -> UIImage? {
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

    private nonisolated static func scaled(_ data: Data, size: Int?) async -> UIImage? {
        guard let source = UIImage(data: data) else { return nil }
        guard let size else { return await source.byPreparingForDisplay() ?? source }
        let scale = CGFloat(size) / max(1, source.size.width, source.size.height)
        let area = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        return await source.byPreparingThumbnail(ofSize: area) ?? source
    }
}

private struct Lettering: Sendable {
    let color: PageColor?
}

extension UIImage {
    /// Whether enough of what's drawn on a transparent background is bright enough to read on a dark page, and
    /// the colour of those parts unless they're white or have several.
    @concurrent fileprivate func lettering() async -> Lettering? {
        guard let pixels = pixels(side: 64) else { return nil }
        var drawn = 0.0, light = 0.0, strength = 0.0
        var total = PageColor(red: 0, green: 0, blue: 0)
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] > 128 {
            // The colours were multiplied by the opacity.
            let alpha = Double(pixels[offset + 3])
            let red = Double(pixels[offset]) / alpha, green = Double(pixels[offset + 1]) / alpha
            let blue = Double(pixels[offset + 2]) / alpha
            drawn += 1
            guard 0.3 * red + 0.59 * green + 0.11 * blue > 0.55 else { continue }
            light += 1
            strength += max(red, green, blue) - min(red, green, blue)
            total.red += red
            total.green += green
            total.blue += blue
        }
        guard drawn > 0, light * 5 >= drawn else { return nil }
        let color = PageColor(red: total.red / light, green: total.green / light, blue: total.blue / light)
        let brightest = max(color.red, color.green, color.blue), darkest = min(color.red, color.green, color.blue)
        // Different colours average out to a grey.
        let single = brightest - darkest > 0.7 * strength / light - 0.03
        return Lettering(color: single && darkest < 0.94 ? color : nil)
    }
}
