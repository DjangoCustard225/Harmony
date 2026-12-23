import Foundation

/// The library grouped and sorted the ways its pages show it. It's built whole from the index, off the
/// main thread, since sorting a large library takes longer than a frame.
public struct LibraryCatalog: Sendable {
    /// Albums by name.
    public private(set) var albums: [Album] = []
    /// Albums with the most recently added first.
    public private(set) var newestAlbums: [Album] = []
    public private(set) var artists: [Artist] = []
    /// Songs in the order the Songs page is set to.
    public private(set) var songs: [Song] = []
    public private(set) var songsByID: [String: Song] = [:]
    public private(set) var albumsByID: [String: Album] = [:]

    public init() {}

    public init(index: LocalLibraryIndex, songOrder: SongSortOrder, reversed: Bool) {
        // Sorting the songs takes longer than everything else together, so it runs beside the rest.
        let sorted = ConcurrentResult { index.songs(sortedBy: songOrder, reversed: reversed) }
        albums = index.albums
        albumsByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        artists = LocalLibraryIndex.artists(from: albums)
        var added: [String: Date] = [:]
        for track in index.tracks {
            let album = track.song.albumId ?? ""
            if added[album].map({ track.added > $0 }) ?? true { added[album] = track.added }
        }
        newestAlbums = albums.sorted { (added[$0.id] ?? .distantPast) > (added[$1.id] ?? .distantPast) }
        songsByID = Dictionary(index.tracks.map { ($0.id, $0.song) }, uniquingKeysWith: { first, _ in first })
        songs = sorted.value
    }
}
