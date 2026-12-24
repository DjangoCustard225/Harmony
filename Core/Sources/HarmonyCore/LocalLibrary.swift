import Foundation

public struct FileFingerprint: Codable, Equatable, Sendable {
    public let sha256: String
    public let size: Int64
    public let modified: Date

    public init(sha256: String, size: Int64, modified: Date) {
        self.sha256 = sha256
        self.size = size
        self.modified = modified
    }
}

public struct LocalTrack: Codable, Identifiable, Sendable {
    public let song: Song
    /// The file's path inside Harmony's folder, or inside its linked folder when `folderID` is set.
    public private(set) var filename: String
    public let artworkFilename: String?
    public private(set) var lyrics: String?
    public let added: Date
    public private(set) var metadata: TrackMetadata?
    public let originalFilename: String?
    public let metadataVersion: Int?
    public private(set) var fingerprint: FileFingerprint?
    /// Changes the user made in Harmony, applied over the file's tags.
    public let edits: TrackEdits?
    /// The linked folder that holds this file, or nil for a copy in Harmony's own folder.
    public let folderID: String?
    public var id: String { song.id }

    public init(
        id: String = UUID().uuidString, filename: String, title: String, artist: String?,
        album: String?, albumArtist: String? = nil, duration: Int? = nil, track: Int? = nil,
        disc: Int? = nil, artworkFilename: String? = nil, lyrics: String? = nil, added: Date = Date(),
        metadata: TrackMetadata? = nil, originalFilename: String? = nil, metadataVersion: Int? = nil,
        fingerprint: FileFingerprint? = nil, edits: TrackEdits? = nil, folderID: String? = nil
    ) {
        let edits = edits?.isEmpty == true ? nil : edits
        let title = edits?.title ?? title
        let artist = edits?.artist ?? artist
        let album = edits?.album ?? album
        let albumArtist = edits?.albumArtist ?? albumArtist
        let track = edits?.track.map(TrackEdits.number) ?? track
        let disc = edits?.disc.map(TrackEdits.number) ?? disc
        let performer = Self.clean(artist) ?? Self.clean(albumArtist) ?? "Unknown artist"
        let albumPerformer = Self.clean(albumArtist) ?? performer
        let albumName = Self.clean(album) ?? "Unknown album"
        let artistID = Self.key([albumPerformer])
        let albumID = Self.key([albumPerformer, albumName])
        self.song = Song(
            id: id, title: Self.clean(title) ?? "Untitled", artist: performer,
            albumArtist: albumPerformer,
            album: albumName, albumId: albumID, artistId: artistID,
            coverArt: artworkFilename == nil ? nil : id, duration: duration, track: track,
            discNumber: disc, suffix: URL(fileURLWithPath: filename).pathExtension)
        self.filename = filename
        self.artworkFilename = artworkFilename
        self.added = added
        let metadata = metadata?.compacted()
        self.metadata = metadata
        // Lyrics the tags already hold aren't stored twice; `lyrics` only keeps ones they lack.
        self.lyrics = lyrics == metadata?.lyrics ? nil : lyrics
        self.originalFilename = originalFilename
        self.metadataVersion = metadataVersion
        self.fingerprint = fingerprint
        self.edits = edits
        self.folderID = folderID
    }

    /// The same song at a new path in its folder, for files moved or renamed outside Harmony.
    public func moved(to path: String) -> LocalTrack {
        var copy = self
        copy.filename = path
        return copy
    }

    public var year: Int? { edits?.year.map(TrackEdits.number) ?? metadata?.year }
    /// An edited year counts for more than the file's full date.
    public var released: ReleaseDate? {
        guard edits?.year != nil else { return metadata?.released }
        return year.flatMap { $0 > 0 ? ReleaseDate(year: $0) : nil }
    }
    public var genre: String? { edits?.genre.map { Self.clean($0) } ?? metadata?.genre }

    /// The values the file's own tags give, before any edits.
    public var tagFields: TrackFields {
        guard let metadata else {
            // Tracks without stored tags fall back to what was indexed.
            return TrackFields(
                title: song.title, artist: song.artist ?? "", albumArtist: song.albumArtist ?? "",
                album: song.album ?? "", track: song.track, disc: song.discNumber)
        }
        let fallbackTitle = originalFilename.map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
        return TrackFields(
            title: metadata.title ?? fallbackTitle ?? song.title, artist: metadata.artist ?? "",
            albumArtist: metadata.albumArtist ?? "", album: metadata.album ?? "", genre: metadata.genre ?? "",
            track: metadata.track, disc: metadata.disc, year: metadata.year)
    }

    /// The values shown in Harmony, with edits applied.
    public var fields: TrackFields { edits?.applied(to: tagFields) ?? tagFields }

    /// This track showing `fields`; values equal to the file's tags aren't stored as edits.
    public func editing(_ fields: TrackFields) -> LocalTrack {
        let tags = tagFields
        let edits = TrackEdits(tags: tags, edited: fields)
        return LocalTrack(
            id: id, filename: filename, title: tags.title, artist: tags.artist, album: tags.album,
            albumArtist: tags.albumArtist, duration: song.duration, track: tags.track, disc: tags.disc,
            artworkFilename: artworkFilename, lyrics: lyrics, added: added, metadata: metadata,
            originalFilename: originalFilename, metadataVersion: metadataVersion, fingerprint: fingerprint,
            edits: edits, folderID: folderID)
    }
    fileprivate mutating func setFingerprint(_ value: FileFingerprint?) { fingerprint = value }
    /// Whether this track holds copies that older versions stored (see `TrackMetadata.compacted`).
    fileprivate var needsCompaction: Bool {
        guard let metadata else { return false }
        return metadata.hasFormatKeys || (lyrics != nil && lyrics == metadata.lyrics)
    }
    fileprivate mutating func compact() {
        metadata = metadata?.compacted()
        if lyrics != nil, lyrics == metadata?.lyrics { lyrics = nil }
    }
    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    private static func key(_ parts: [String]) -> String {
        // Length prefixes avoid collisions when names contain separators.
        parts.map {
            let s = $0.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"));
            return "\(s.utf8.count):\(s)"
        }.joined()
    }
}

/// A song whose folder was unlinked, remembered by its file's contents so that linking the folder
/// again gives the song back its ID, and with it its places in playlists and favourites.
public struct RetiredTrack: Codable, Equatable, Sendable {
    public let id: String
    public let fingerprint: FileFingerprint
}

public struct LocalLibraryIndex: Codable, Sendable {
    public private(set) var tracks: [LocalTrack] { didSet { tracksVersion = UUID() } }
    /// Changes whenever `tracks` does (but not for folder changes), so caches built from the
    /// tracks can tell whether they're still current. Not saved.
    public private(set) var tracksVersion = UUID()
    public private(set) var folders: [LinkedFolder]
    public private(set) var retired: [RetiredTrack]
    public init(tracks: [LocalTrack] = [], folders: [LinkedFolder] = [], retired: [RetiredTrack] = []) {
        self.tracks = tracks
        self.folders = folders
        self.retired = retired
    }

    private enum CodingKeys: String, CodingKey { case tracks, folders, retired }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try container.decode([LocalTrack].self, forKey: .tracks)
        // Libraries saved before linked folders existed have no "folders" key.
        folders = try container.decodeIfPresent([LinkedFolder].self, forKey: .folders) ?? []
        retired = try container.decodeIfPresent([RetiredTrack].self, forKey: .retired) ?? []
    }

    /// Drops tag and lyrics copies that older versions saved; returns whether anything changed.
    public mutating func compact() -> Bool {
        let stale = tracks.indices.filter { tracks[$0].needsCompaction }
        for position in stale { tracks[position].compact() }
        return !stale.isEmpty
    }

    public func folder(_ id: String) -> LinkedFolder? { folders.first { $0.id == id } }
    public func tracks(inFolder id: String?) -> [LocalTrack] { tracks.filter { $0.folderID == id } }
    public func songCount(inFolder id: String) -> Int { tracks.count { $0.folderID == id } }
    public mutating func addFolder(_ folder: LinkedFolder) {
        guard self.folder(folder.id) == nil else { return updateFolder(folder) }
        folders.append(folder)
    }
    public mutating func updateFolder(_ folder: LinkedFolder) {
        guard let position = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[position] = folder
    }
    /// Unlinks a folder and drops its songs from the index; returns the dropped songs.
    public mutating func removeFolder(_ id: String) -> [LocalTrack] {
        let removed = tracks(inFolder: id)
        tracks.removeAll { $0.folderID == id }
        folders.removeAll { $0.id == id }
        let remembered = removed.compactMap { track in
            track.fingerprint.map { RetiredTrack(id: track.id, fingerprint: $0) }
        }
        let ids = Set(remembered.map(\.id))
        retired = retired.filter { !ids.contains($0.id) } + remembered
        if !removed.isEmpty { retrySkipped() }
        return removed
    }
    /// The ID an unlinked song with these contents had, for the same file coming back.
    public func retiredID(for fingerprint: FileFingerprint) -> String? {
        retired.first {
            $0.fingerprint.size == fingerprint.size && $0.fingerprint.sha256 == fingerprint.sha256
        }?.id
    }
    /// Removes a linked song from the index and remembers its path, so rescans don't add it back.
    public mutating func hide(_ trackID: String) {
        guard let track = tracks.first(where: { $0.id == trackID }), let folderID = track.folderID,
            var folder = folder(folderID)
        else { return }
        if !folder.hidden.contains(track.filename) { folder.hidden.append(track.filename) }
        updateFolder(folder)
        remove(trackID)
    }
    public mutating func append(_ track: LocalTrack) {
        tracks.append(track)
        retired.removeAll { $0.id == track.id }
    }
    public mutating func remove(_ id: String) { remove([id]) }
    public mutating func remove(_ ids: Set<String>) {
        guard tracks.contains(where: { ids.contains($0.id) }) else { return }
        tracks.removeAll { ids.contains($0.id) }
        retrySkipped()
    }
    /// A skipped copy may now be the only one left, so the next scans check them again.
    private mutating func retrySkipped() {
        for position in folders.indices { folders[position].skipped = [] }
    }
    /// Swaps in new versions of tracks, matched by ID.
    public mutating func replace(_ updated: [LocalTrack]) {
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        guard !byID.isEmpty else { return }
        for position in tracks.indices {
            if let track = byID[tracks[position].id] { tracks[position] = track }
        }
    }
    /// Records what songs' files hold now, by ID; nil for a file that couldn't be read.
    public mutating func setFingerprints(_ fingerprints: [String: FileFingerprint?]) {
        for position in tracks.indices {
            if let fingerprint = fingerprints[tracks[position].id] { tracks[position].setFingerprint(fingerprint) }
        }
    }
    public var duplicateGroups: [[LocalTrack]] {
        let checked = tracks.filter { $0.fingerprint != nil }
        return Dictionary(grouping: checked, by: { "\($0.fingerprint!.size):\($0.fingerprint!.sha256)" }).values
            .filter { $0.count > 1 }
            .map { $0.sorted { $0.added == $1.added ? $0.id < $1.id : $0.added < $1.added } }
            .sorted { $0[0].song.title.localizedStandardCompare($1[0].song.title) == .orderedAscending }
    }
    /// Different files that are probably the same recording: same title and artist (ignoring case and
    /// accents) and lengths within two seconds, like a retagged copy in a linked folder. Byte-identical
    /// copies are left to `duplicateGroups`. Oldest first, like `duplicateGroups`.
    public var similarGroups: [[LocalTrack]] {
        func normalized(_ value: String) -> String {
            value.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")
            )
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let timed = tracks.filter { $0.song.duration != nil }
        let byName = Dictionary(grouping: timed) {
            "\(normalized($0.song.title))\u{0}\(normalized($0.song.artistName))"
        }
        var groups: [[LocalTrack]] = []
        for candidates in byName.values where candidates.count > 1 {
            var cluster: [LocalTrack] = []
            for track in candidates.sorted(by: { $0.song.duration! < $1.song.duration! }) {
                if let last = cluster.last, track.song.duration! - last.song.duration! > 2 {
                    groups.append(cluster)
                    cluster = []
                }
                cluster.append(track)
            }
            groups.append(cluster)
        }
        return groups.filter { group in
            // Skip groups that are entirely one identical file.
            group.count > 1 && Set(group.map { $0.fingerprint.map { "\($0.size):\($0.sha256)" } ?? $0.id }).count > 1
        }
        .map { $0.sorted { $0.added == $1.added ? $0.id < $1.id : $0.added < $1.added } }
        .sorted { $0[0].song.title.localizedStandardCompare($1[0].song.title) == .orderedAscending }
    }
    public var albums: [Album] {
        Dictionary(grouping: tracks, by: { $0.song.albumId ?? "" }).map { id, entries in
            let ordered = entries.map(\.song).sorted {
                if ($0.discNumber ?? 1) != ($1.discNumber ?? 1) { return ($0.discNumber ?? 1) < ($1.discNumber ?? 1) }
                if ($0.track ?? 0) != ($1.track ?? 0) { return ($0.track ?? 0) < ($1.track ?? 0) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let first = ordered[0]
            // Every song on an album says the same about it, so one is enough.
            let tags = entries.first { $0.id == first.id }
            return Album(
                id: id, name: first.album ?? "Unknown album", artist: first.albumArtist ?? first.artistName,
                artistId: first.artistId,
                coverArt: ordered.compactMap(\.coverArt).first,
                duration: ordered.reduce(0) { $0 + ($1.duration ?? 0) },
                year: entries.lazy.compactMap(\.year).first,
                genre: entries.lazy.compactMap(\.genre).first,
                song: ordered, released: tags?.released ?? entries.lazy.compactMap(\.released).first,
                releaseTypes: tags?.metadata?.releaseTypes ?? [], isCompilation: tags?.metadata?.isCompilation ?? false)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Artists for already-grouped `albums`, so the library isn't grouped twice.
    public static func artists(from albums: [Album]) -> [Artist] {
        Dictionary(grouping: albums, by: { $0.artistId ?? "" }).map { id, albums in
            Artist(
                id: id, name: albums[0].artistName, coverArt: albums.compactMap(\.coverArt).first,
                album: albums)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Finds an index's tracks by ID or by contents, without searching through all of them.
public struct TrackLookup: Sendable {
    /// The `tracksVersion` it was made for; it's out of date for any other.
    public private(set) var version: UUID
    private var positions: [String: Int] = [:]
    private var contents: [String: Int] = [:]

    public init(_ index: LocalLibraryIndex) {
        version = index.tracksVersion
        positions.reserveCapacity(index.tracks.count)
        contents.reserveCapacity(index.tracks.count)
        for position in index.tracks.indices { add(index.tracks[position], at: position) }
    }

    /// Catches up with one track added at the end, which is far quicker than starting over.
    public mutating func appended(in index: LocalLibraryIndex) {
        guard let track = index.tracks.last else { return }
        add(track, at: index.tracks.count - 1)
        version = index.tracksVersion
    }

    /// The first of several tracks with the same ID or contents counts.
    private mutating func add(_ track: LocalTrack, at position: Int) {
        if positions[track.id] == nil { positions[track.id] = position }
        if let hash = track.fingerprint?.sha256, contents[hash] == nil { contents[hash] = position }
    }

    public func track(_ id: String, in index: LocalLibraryIndex) -> LocalTrack? {
        positions[id].map { index.tracks[$0] }
    }
    public func track(matching fingerprint: FileFingerprint, in index: LocalLibraryIndex) -> LocalTrack? {
        contents[fingerprint.sha256].map { index.tracks[$0] }
    }
}

extension SearchResults {
    /// Albums, artists and songs matching `query`, ignoring case and accents. Matching songs are
    /// listed by title; albums and artists keep the given order.
    public static func matching(_ query: String, albums: [Album], artists: [Artist], songs: [Song]) -> SearchResults {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchResults() }
        return SearchResults(
            album: albums.filter {
                $0.name.localizedStandardContains(term) || $0.artistName.localizedStandardContains(term)
            },
            artist: artists.filter { $0.name.localizedStandardContains(term) },
            song: songs.filter {
                $0.title.localizedStandardContains(term) || $0.artistName.localizedStandardContains(term)
                    || ($0.albumArtist?.localizedStandardContains(term) ?? false)
                    || ($0.album?.localizedStandardContains(term) ?? false)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
    }
}
