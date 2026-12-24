import Foundation

public struct Album: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artist: String?
    public let artistId: String?
    public let coverArt: String?
    public let duration: Int?
    public let year: Int?
    public let genre: String?
    public let song: [Song]?
    /// When it came out, as far as the files say.
    public var released: ReleaseDate? = nil
    /// Such as "album", "single" or "compilation", in lower case and often empty.
    public var releaseTypes: Set<String> = []
    public var isCompilation = false
    public var artistName: String { nonempty(artist) ?? "Unknown artist" }
    public var songs: [Song] {
        guard let albumArtist = nonempty(artist) else { return song ?? [] }
        return (song ?? []).map { $0.withAlbumArtistFallback(albumArtist) }
    }
}

public struct Song: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String?
    public var albumArtist: String?
    public let album: String?
    public let albumId: String?
    public let artistId: String?
    public let coverArt: String?
    public let duration: Int?
    public let track: Int?
    public let discNumber: Int?
    public let suffix: String?
    public var artistName: String { nonempty(artist) ?? nonempty(albumArtist) ?? "Unknown artist" }

    func withAlbumArtistFallback(_ name: String) -> Song {
        guard nonempty(albumArtist) == nil else { return self }
        var song = self
        song.albumArtist = name
        return song
    }
}

extension Album {
    public init?(song: Song) {
        guard let id = song.albumId, !id.isEmpty else { return nil }
        self.init(
            id: id, name: song.album ?? "Unknown album", artist: song.artistName,
            artistId: song.artist == song.artistName ? song.artistId : nil,
            coverArt: song.coverArt, duration: nil, year: nil, genre: nil, song: nil)
    }
}

/// The value trimmed, or nil when nothing is left.
private func nonempty(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
}

public struct Artist: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let coverArt: String?
    public let album: [Album]?
    public var albums: [Album] { album ?? [] }
    public init(id: String, name: String, coverArt: String? = nil, album: [Album]? = nil) {
        self.id = id
        self.name = name
        self.coverArt = coverArt
        self.album = album
    }
}

/// A genre and the albums tagged with it.
public struct Genre: Identifiable, Hashable, Sendable {
    public let name: String
    public let albumIDs: [String]
    public var id: String { name }
}

public struct SearchResults: Codable, Sendable {
    public let album: [Album]?
    public let artist: [Artist]?
    public let song: [Song]?
    public var albums: [Album] { album ?? [] }
    public var artists: [Artist] { artist ?? [] }
    public var songs: [Song] { song ?? [] }
    public var isEmpty: Bool { albums.isEmpty && artists.isEmpty && songs.isEmpty }
    public init(album: [Album] = [], artist: [Artist] = [], song: [Song] = []) {
        self.album = album
        self.artist = artist
        self.song = song
    }
}

public enum AlbumOrder: String, CaseIterable, Identifiable, Sendable {
    case alphabeticalByName, newest
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .alphabeticalByName: "A–Z"
        case .newest: "Recently added"
        }
    }
}

public enum TimeLabel {
    /// A position or length, such as "3:07" or "1:15:30".
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(max(0, seconds))
        guard value >= 3600 else { return String(format: "%d:%02d", value / 60, value % 60) }
        return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }

    /// A total length rounded to the minute, such as "48 min" or "1 hr 5 min". Anything playable
    /// shows at least a minute, so a short single doesn't read as "0 min".
    public static func duration(_ seconds: Int) -> String {
        guard seconds > 0 else { return "0 min" }
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }
}
