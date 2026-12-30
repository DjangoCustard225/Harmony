import Foundation

/// The library grouped and sorted the ways its pages show it. It's built whole from the index, off the
/// main thread, since sorting a large library takes longer than a frame.
public struct LibraryCatalog: Sendable {
    /// Albums by name.
    public private(set) var albums: [Album] = []
    /// Albums with the most recently added first.
    public private(set) var newestAlbums: [Album] = []
    public private(set) var artists: [Artist] = []
    /// Genres with the most albums first.
    public private(set) var genres: [Genre] = []
    /// Songs in the order the Songs page is set to.
    public private(set) var songs: [Song] = []
    public private(set) var songsByID: [String: Song] = [:]
    public private(set) var albumsByID: [String: Album] = [:]
    public private(set) var artistsByID: [String: Artist] = [:]
    private var artistsByName: [String: Artist] = [:]

    public init() {}

    public init(index: LocalLibraryIndex, songOrder: SongSortOrder, reversed: Bool) {
        // Sorting the songs takes longer than everything else together, so it runs beside the rest.
        let sorted = ConcurrentResult { index.songs(sortedBy: songOrder, reversed: reversed) }
        albums = index.albums
        albumsByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        artists = LocalLibraryIndex.artists(from: albums)
        artistsByID = Dictionary(artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        artistsByName = Dictionary(
            artists.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        genres = Self.genres(of: albums)
        var added: [String: Date] = [:]
        for track in index.tracks {
            let album = track.song.albumId ?? ""
            if added[album].map({ track.added > $0 }) ?? true { added[album] = track.added }
        }
        newestAlbums = albums.sorted { (added[$0.id] ?? .distantPast) > (added[$1.id] ?? .distantPast) }
        songsByID = Dictionary(index.tracks.map { ($0.id, $0.song) }, uniquingKeysWith: { first, _ in first })
        songs = sorted.value
    }

    /// The artist with this name, in any case.
    public func artist(named name: String) -> Artist? { artistsByName[name.lowercased()] }

    /// The new IDs of albums and artists in `old` that go by another name now. IDs are made of names, so once
    /// all of an album's songs have a new one, nothing is left under the old.
    public func renames(since old: LibraryCatalog) -> [String: String] {
        var renames: [String: String] = [:]
        func follow(_ id: String, _ songs: [Song], to newID: (Song) -> String?) {
            let found = Set(songs.compactMap { songsByID[$0.id].flatMap(newID) })
            // Songs that went separate ways leave nothing to follow.
            if found.count == 1 { renames[id] = found.first }
        }
        for album in old.albums where albumsByID[album.id] == nil {
            follow(album.id, album.song ?? [], to: \.albumId)
        }
        for artist in old.artists where artistsByID[artist.id] == nil {
            follow(artist.id, artist.albums.flatMap { $0.song ?? [] }, to: \.artistId)
        }
        return renames
    }

    /// An album can have several genres, and the same one can be written in different cases.
    private static func genres(of albums: [Album]) -> [Genre] {
        var names: [String: String] = [:]
        var ids: [String: [String]] = [:]
        for album in albums {
            var seen = Set<String>()
            for part in (album.genre ?? "").split(separator: ";") {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines), key = name.lowercased()
                guard !name.isEmpty, seen.insert(key).inserted else { continue }
                if names[key] == nil { names[key] = name }
                ids[key, default: []].append(album.id)
            }
        }
        return names.map { Genre(name: $1, albumIDs: ids[$0] ?? []) }.sorted {
            $0.albumIDs.count == $1.albumIDs.count
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.albumIDs.count > $1.albumIDs.count
        }
    }
}
