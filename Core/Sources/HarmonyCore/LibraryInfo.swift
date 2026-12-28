import Foundation

/// The name of an album as it's looked up.
public struct AlbumName: Hashable, Sendable {
    public let name, artist: String
    /// Under which what's found is saved.
    public let key: String

    public init?(_ song: Song) {
        self.init(name: song.album, artist: song.albumArtist ?? song.artist)
    }

    init?(name: String?, artist: String?) {
        guard let name, let artist, !name.isEmpty, !artist.isEmpty else { return nil }
        self.name = name
        self.artist = artist
        key = [artist, name].map(ArtistProfileClient.normalized).joined(separator: "\n")
    }
}

/// Which artists and albums the library has, to look them up ahead of time and to clear what's saved about others.
public struct LibraryInfo: Sendable {
    public enum Item: Equatable, Sendable {
        case artist(String)
        case album(AlbumName)
    }
    /// The keys of everyone credited on a song or an album.
    public let artistKeys: Set<String>
    public let albumKeys: Set<String>
    /// Each artist and album once, starting with the music added last.
    public let items: [Item]

    public init(songs: [Song], newestAlbums: [Album]) {
        var artists = Set<String>(), albums = Set<AlbumName>(), items: [Item] = []
        var listedArtists = Set<String>(), listedAlbums = Set<String>()
        for album in newestAlbums {
            let songs = album.songs
            artists.insert(album.artistName)
            if listedArtists.insert(ArtistProfileClient.normalized(album.artistName)).inserted {
                items.append(.artist(album.artistName))
            }
            // An album's page adds the album's artist to songs that don't name one.
            if let first = songs.first.flatMap(AlbumName.init) {
                albums.insert(first)
                if listedAlbums.insert(first.key).inserted { items.append(.album(first)) }
            }
        }
        // Each name is made comparable once, since a library has far more songs than artists.
        var credits = Set<[String?]>()
        for song in songs where credits.insert([song.artist, song.albumArtist, song.album]).inserted {
            artists.insert(song.artistName)
            if let artist = song.albumArtist { artists.insert(artist) }
            if let album = AlbumName(song) { albums.insert(album) }
        }
        artistKeys = Set(artists.map(ArtistProfileClient.normalized))
        albumKeys = Set(albums.map(\.key))
        self.items = items
    }
}

/// When to clear something that was saved about an artist or album.
public enum SavedInfoReview: Equatable, Sendable {
    /// Still needed, or not needed `since` a while ago.
    case keep(since: Date?)
    case clear

    /// How long things are kept once nothing in the library needs them, in case the music comes back, such as when
    /// a folder is linked again.
    public static let grace: TimeInterval = 7 * 86400

    public init(unusedSince since: Date?, isNeeded: Bool, now: Date = Date()) {
        if isNeeded {
            self = .keep(since: nil)
        } else if let since, since <= now {
            self = now.timeIntervalSince(since) < Self.grace ? .keep(since: since) : .clear
        } else {
            // Not needed as of now, or since a time to come, after the clock was changed.
            self = .keep(since: now)
        }
    }
}

/// How many things may still be looked up ahead of time today.
public struct DailyAllowance: Equatable, Sendable {
    public let limit: Int
    public private(set) var day: Int
    public private(set) var used: Int

    public init(limit: Int, day: Int = 0, used: Int = 0) {
        self.limit = limit
        self.day = day
        self.used = used
    }

    /// Uses one up. False if today's are gone.
    public mutating func take(now: Date = Date()) -> Bool {
        let today = Int(now.timeIntervalSince1970 / 86400)
        if today != day { (day, used) = (today, 0) }
        guard used < limit else { return false }
        used += 1
        return true
    }
}
