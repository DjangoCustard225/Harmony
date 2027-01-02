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
        /// Since when no one in the library has this name.
        var unused: Date?
    }
    private nonisolated static let providerVersion = 10
    /// What's known about one artist. Views only follow the artists they show, so a lookup that finishes
    /// doesn't update every photo on screen.
    @Observable
    final class Record {
        fileprivate var entry: Entry?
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
    }
    private var records: [String: Record] = [:]
    /// When a photo last failed to download, by its URL.
    private var photoFailures: [URL: Date] = [:]
    private var photoKeys: [URL: String] = [:]
    private static let retryDelay: TimeInterval = 60
    private let client: ArtistProfileClient
    private var tasks: [String: Task<Void, Never>] = [:]
    private var photoTasks: [String: Task<UIImage?, Never>] = [:]
    /// Artists in lists that haven't been looked up. The last ones asked for are likely still on screen, so they
    /// go first.
    private var waiting: [String] = []
    private var lookups = 0
    private static let lookupsAtOnce = 3
    private let images = NSCache<NSString, UIImage>()
    private let directory: URL?
    /// Reading saved profiles, which happens off the main thread after launch.
    private var restoring: Task<Void, Never>?
    /// The latest write of Profiles.json; each one waits for the one before.
    private var persisting: Task<Void, Never>?
    private var persistScheduled = false
    /// Who is being looked up ahead of time.
    private var ahead: String?
    /// Whether something was looked up ahead of time that isn't written yet.
    private var hasUnsaved = false
    /// Whether the saved profiles could be read. Without them there's no telling which photos are still needed.
    private var isRestored = false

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
            isRestored = true
            // What was fetched while the files were read is newer.
            for (key, entry) in saved.entries where record(key).entry == nil { record(key).entry = entry }
            if saved.changed { persist() }
        }
    }
    /// Reads saved profiles, keeping only Apple's pictures of those from an earlier version. Photos that are
    /// dropped are deleted; `changed` says the file needs writing again.
    private nonisolated static func restore(from directory: URL)
        -> (entries: [String: Entry], changed: Bool)?
    {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // All of it can be downloaded again, so it doesn't take up space in backups.
        var folder = directory, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Profiles.json")) else { return nil }
        guard let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            // Written by a build that saved profiles differently. It's only a cache, so start over.
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return nil
        }
        var changed = false
        let entries = saved.mapValues { entry in
            guard entry.providerVersion != providerVersion else { return entry }
            let kept = entry.profile?.applePicturesOnly
            if kept != entry.profile { changed = true }
            if let url = entry.profile?.photoURL, kept?.photoURL != url {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name(of: url) + ".image"))
            }
            return Entry(
                profile: kept, fetched: entry.fetched, providerVersion: entry.providerVersion, unused: entry.unused)
        }
        // Rankings used to be saved on their own.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("Charts.json"))
        return (entries, changed)
    }
    /// Writes shortly, since each write holds every artist and scrolling a list looks up many.
    private func persist() {
        guard !ArtistProfileClient.isAhead else {
            hasUnsaved = true
            return
        }
        guard let directory, !persistScheduled else { return }
        persistScheduled = true
        let previous = persisting
        persisting = Task {
            await previous?.value
            try? await Task.sleep(for: .seconds(2))
            persistScheduled = false
            hasUnsaved = false
            let entries = records.compactMapValues(\.entry)
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(entries) {
                    try? data.write(to: directory.appendingPathComponent("Profiles.json"), options: .atomic)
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
        return !hasPhoto(artist) && (Self.isFresh(record.entry, days: 30) || record.error != nil || !Self.isEnabled)
    }
    static var isEnabled: Bool {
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

    /// Looks up everything about an artist for their page, unless that was done in the last week.
    func load(_ artist: Artist, force: Bool = false) async {
        await restoring?.value
        let record = record(for: artist)
        guard Self.isEnabled else { return }
        if !force {
            let isCurrent = record.entry?.providerVersion == Self.providerVersion
            guard !(isCurrent && Self.isFresh(record.entry, days: 7)), !Self.isRecent(record.failed) else { return }
        }
        await lookUp(artist.name)
        if force {
            if let url = record.entry?.profile?.photoURL { photoFailures[url] = nil }
            record.revision += 1
        }
    }

    /// What's known about an artist in a list. Without a recent photo they're put in line to be looked up.
    func profile(_ artist: Artist) async -> ArtistProfile? {
        await restoring?.value
        let record = record(for: artist)
        guard Self.isEnabled else { return nil }
        if !Self.isFresh(record.entry, days: 30), !Self.isRecent(record.failed), !waiting.contains(artist.name) {
            waiting.append(artist.name)
            lookUpWaiting()
        }
        return record.entry?.profile
    }

    private func lookUpWaiting() {
        guard lookups < Self.lookupsAtOnce else { return }
        lookups += 1
        Task {
            while let name = waiting.popLast() {
                // Their page may have been opened in the meantime.
                let entry = record(ArtistProfileClient.normalized(name)).entry
                if Self.isEnabled, !Self.isFresh(entry, days: 30) { await lookUp(name) }
            }
            lookups -= 1
        }
    }

    private func lookUp(_ name: String) async {
        let key = ArtistProfileClient.normalized(name), record = record(key)
        if let task = tasks[key] {
            let wasAhead = ahead == key
            await task.value
            // Those give up without Wi-Fi, which isn't good enough for a page that's open.
            guard wasAhead, !ArtistProfileClient.isAhead, record.entry == nil else { return }
            return await lookUp(name)
        }
        if record.error != nil { record.error = nil }
        let task = Task {
            defer { tasks[key] = nil }
            do {
                let known = record.entry?.profile
                let found = try await client.profile(name: name, known: known?.page)
                // Apple Music's pages change now and then. What can't be read any more stays as it was.
                let profile = found?.filled(from: known) ?? known
                record.entry = Entry(profile: profile, fetched: Date(), providerVersion: Self.providerVersion)
                record.failed = nil
                persist()
            } catch {
                // No one asked for these, so there's nothing to report.
                guard !ArtistProfileClient.isAhead else { return }
                record.error = "Artist details couldn’t load. Check your connection and try again."
                record.failed = Date()
            }
        }
        tasks[key] = task
        await task.value
    }

    /// Artists that weren't found are looked up again after a day, and those that an earlier version saved
    /// without a photo right away.
    private static func isFresh(_ entry: Entry?, days: Double) -> Bool {
        guard let entry, entry.providerVersion == providerVersion || entry.profile?.photoURL != nil else {
            return false
        }
        return Date().timeIntervalSince(entry.fetched) < (entry.profile == nil ? 1 : days) * 86400
    }
    private static func isRecent(_ failure: Date?) -> Bool {
        failure.map { Date().timeIntervalSince($0) < retryDelay } ?? false
    }

    private func photoKey(_ url: URL) -> String {
        if let key = photoKeys[url] { return key }
        let key = Self.name(of: url)
        photoKeys[url] = key
        return key
    }
    /// What a photo is saved as.
    private nonisolated static func name(of url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// The saved square is enough for everything but the band across an iPad, which Apple Music crops around
    /// the faces.
    private nonisolated static func address(of profile: ArtistProfile, size: Int) -> URL? {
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
        guard let data = await download(url), let image = await scaled(data, size: size) else { return nil }
        if let file { try? data.write(to: file, options: .atomic) }
        return image
    }

    @concurrent private static func download(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        request.yieldIfAhead()
        guard let (data, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            data.count <= 16 * 1024 * 1024
        else { return nil }
        return data
    }

    // MARK: Ahead of time

    /// Whether someone waits for a lookup.
    var isBusy: Bool { !tasks.isEmpty || !waiting.isEmpty || !photoTasks.isEmpty }

    /// Whether an artist has been looked up, however long ago.
    func isKnown(_ name: String) -> Bool { records[ArtistProfileClient.normalized(name)]?.entry != nil }

    /// Looks an artist up and saves their photo, for when they're shown. False if that didn't work.
    func lookUpAhead(_ name: String) async -> Bool {
        await restoring?.value
        guard !isKnown(name) else { return true }
        let key = ArtistProfileClient.normalized(name)
        ahead = key
        await lookUp(name)
        ahead = nil
        guard let entry = records[key]?.entry else { return false }
        guard let url = entry.profile?.photoURL, let directory else { return true }
        return await Self.savePhoto(url, to: directory.file(photoKey(url) + ".image"))
    }

    /// Only the file is kept. Making a picture of it is left for when it's shown.
    @concurrent private static func savePhoto(_ url: URL, to file: URL) async -> Bool {
        guard !FileManager.default.fileExists(atPath: file.path) else { return true }
        guard let data = await download(url), UIImage(data: data) != nil else { return false }
        return (try? data.write(to: file, options: .atomic)) != nil
    }

    /// Writes what was looked up ahead of time.
    func save() { if hasUnsaved { persist() } }

    // MARK: Clearing

    /// Clears what's saved about artists that have been gone from the library for a while. `keys` are the ones in it.
    func tidy(keeping keys: Set<String>) async {
        await restoring?.value
        guard isRestored else { return }
        var changed = false
        for (key, record) in records {
            guard let entry = record.entry else { continue }
            switch SavedInfoReview(unusedSince: entry.unused, isNeeded: keys.contains(key)) {
            case .keep(let since):
                guard since != entry.unused else { continue }
                record.entry?.unused = since
            case .clear: records[key] = nil
            }
            changed = true
        }
        if changed { persist() }
        guard let directory else { return }
        await Self.removePhotos(from: directory, except: records.values.compactMap(\.entry?.profile))
    }

    /// Also removes photos an artist no longer has.
    @concurrent private static func removePhotos(from directory: URL, except profiles: [ArtistProfile]) async {
        let kept = Set(
            profiles.flatMap { [$0.photoURL, address(of: $0, size: bandPixels), $0.logoURL] }
                .compactMap { $0.map { name(of: $0) + ".image" } })
        directory.removeFiles(ofType: ["image"], except: kept)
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
