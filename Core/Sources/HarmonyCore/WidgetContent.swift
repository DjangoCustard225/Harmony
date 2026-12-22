import Foundation

/// What the widgets show, written by the app into the container it shares with them.
public struct WidgetContent: Codable, Equatable, Sendable {
    public struct NowPlaying: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String?
        /// The cover's file name in the shared folder.
        public var cover: String?
        public var duration: Double
        /// Seconds into the song at `date`.
        public var elapsed: Double
        public var date: Date
        public var isPlaying: Bool

        public init(
            title: String, artist: String, album: String?, cover: String?, duration: Double, elapsed: Double,
            date: Date, isPlaying: Bool
        ) {
            self.title = title
            self.artist = artist
            self.album = album
            self.cover = cover
            self.duration = duration
            self.elapsed = elapsed
            self.date = date
            self.isPlaying = isPlaying
        }

        /// When the song began and will end if it plays on, for a progress bar that moves by itself.
        public var span: ClosedRange<Date>? {
            guard isPlaying, duration > 0, elapsed < duration else { return nil }
            let start = date.addingTimeInterval(-elapsed)
            return start...start.addingTimeInterval(duration)
        }

        public var progress: Double { duration > 0 ? min(1, max(0, elapsed / duration)) : 0 }

        /// Whether both would look the same on screen, give or take a second of the song.
        func looksLike(_ other: NowPlaying) -> Bool {
            var moved = other
            moved.elapsed = elapsed
            moved.date = date
            guard self == moved else { return false }
            let drift = isPlaying ? other.date.timeIntervalSince(date) : 0
            return abs(elapsed + drift - other.elapsed) < 1.5
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public var title: String
        public var subtitle: String?
        public var cover: String?
        /// Opened when the item is tapped; nil for songs in the queue.
        public var link: WidgetLink?

        public init(title: String, subtitle: String? = nil, cover: String? = nil, link: WidgetLink? = nil) {
            self.title = title
            self.subtitle = subtitle
            self.cover = cover
            self.link = link
        }
    }

    public var nowPlaying: NowPlaying?
    public var upNext: [Item]
    public var recent: [Item]
    public var favorites: [Item]

    public init(nowPlaying: NowPlaying? = nil, upNext: [Item] = [], recent: [Item] = [], favorites: [Item] = []) {
        self.nowPlaying = nowPlaying
        self.upNext = upNext
        self.recent = recent
        self.favorites = favorites
    }

    public func playerLooksLike(_ other: WidgetContent) -> Bool {
        guard upNext == other.upNext else { return false }
        switch (nowPlaying, other.nowPlaying) {
        case (nil, nil): return true
        case (let a?, let b?): return a.looksLike(b)
        default: return false
        }
    }

    public var covers: Set<String> {
        Set((upNext + recent + favorites).compactMap(\.cover) + [nowPlaying?.cover].compactMap { $0 })
    }

    public static let fileName = "Content.json"
    public static func load(from folder: URL? = SharedContainer.widgets) -> WidgetContent {
        guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
            let content = try? JSONDecoder().decode(WidgetContent.self, from: data)
        else { return WidgetContent() }
        return content
    }
    public func save(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// A page a widget opens in the app, as a `harmony://` address.
public enum WidgetLink: Codable, Equatable, Sendable {
    case player
    case album(String)
    case artist(String)
    case playlist(String)

    private var parts: (page: String, id: String?) {
        switch self {
        case .player: ("player", nil)
        case .album(let id): ("album", id)
        case .artist(let id): ("artist", id)
        case .playlist(let id): ("playlist", id)
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = "harmony"
        components.host = parts.page
        if let id = parts.id { components.queryItems = [URLQueryItem(name: "id", value: id)] }
        return components.url!
    }

    public init?(_ url: URL) {
        guard url.scheme == "harmony", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let id = components.queryItems?.first { $0.name == "id" }?.value
        switch (components.host, id) {
        case ("player", _): self = .player
        case ("album", let id?): self = .album(id)
        case ("artist", let id?): self = .artist(id)
        case ("playlist", let id?): self = .playlist(id)
        default: return nil
        }
    }
}

/// The folder the app and its widgets share.
public enum SharedContainer {
    static let group = "group.app.harmony.music"

    public static var widgets: URL? {
        #if canImport(Darwin)
            for group in groups {
                if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                    return url.appendingPathComponent("Widgets", isDirectory: true)
                }
            }
        #endif
        return nil
    }

    /// Sideloading tools rename the group to suit the signing account and list the new name in the
    /// app's Info.plist, so those are tried first.
    private static var groups: [String] {
        var bundles = [Bundle.main]
        // A widget extension lives at Harmony.app/PlugIns/HarmonyWidgets.appex.
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if app.pathExtension == "app", let bundle = Bundle(url: app) { bundles.append(bundle) }
        return bundles.flatMap { $0.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [] } + [group]
    }
}
