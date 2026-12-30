import Foundation

/// Songs, albums, artists and playlists the user starred, each list oldest first.
public struct Favorites: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case song, album, artist, playlist }

    public private(set) var songs: [String] = []
    public private(set) var albums: [String] = []
    public private(set) var artists: [String] = []
    public private(set) var playlists: [String] = []

    public init() {}

    public func contains(_ id: String, as kind: Kind) -> Bool { ids(kind).contains(id) }

    /// Stars the item, or unstars it when it's already a favorite.
    public mutating func toggle(_ id: String, as kind: Kind) {
        var list = ids(kind)
        if let index = list.firstIndex(of: id) { list.remove(at: index) } else { list.append(id) }
        switch kind {
        case .song: songs = list
        case .album: albums = list
        case .artist: artists = list
        case .playlist: playlists = list
        }
    }

    /// Keeps renamed albums and artists starred (see `LibraryCatalog.renames`). Returns whether any were.
    public mutating func follow(_ renames: [String: String]) -> Bool {
        func moved(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.map { renames[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        let before = self
        albums = moved(albums)
        artists = moved(artists)
        return self != before
    }

    public func ids(_ kind: Kind) -> [String] {
        switch kind {
        case .song: songs
        case .album: albums
        case .artist: artists
        case .playlist: playlists
        }
    }

    public var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty
    }

    private enum CodingKeys: String, CodingKey { case songs, albums, artists, playlists }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        songs = try container.decodeIfPresent([String].self, forKey: .songs) ?? []
        albums = try container.decodeIfPresent([String].self, forKey: .albums) ?? []
        artists = try container.decodeIfPresent([String].self, forKey: .artists) ?? []
        playlists = try container.decodeIfPresent([String].self, forKey: .playlists) ?? []
    }
}
