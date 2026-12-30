import XCTest
@testable import HarmonyCore

final class LibraryCatalogTests: XCTestCase {
    func testCompactingDropsFormatCopiesButKeepsTheirOwnTags() {
        let metadata = TrackMetadata(tags: [
            "ARTIST": ["Band"], "ID3/TPE1": ["Band"], "ID3/TXXX": ["Only here"],
            "LYRICS": ["La la"], "ID3/USLT": ["La la"],
        ])
        let compact = metadata.compacted()
        XCTAssertEqual(compact.tags.keys.sorted(), ["ARTIST", "ID3/TXXX", "LYRICS"])
        XCTAssertEqual(compact.artist, "Band")
        XCTAssertEqual(compact.lyrics, "La la")
    }

    func testLookupsIgnoreCaseSpacingAndPunctuationInTagNames() {
        let metadata = TrackMetadata(tags: [
            "album artist": ["First"], "ALBUM_ARTIST": ["Second"], "Date": ["2019-05-01"], "GENRE": ["Rock"],
        ])
        XCTAssertEqual(metadata.albumArtist, "Second; First")
        XCTAssertEqual(metadata.year, 2019)
        XCTAssertNil(TrackMetadata(tags: ["GENRES": ["Pop"]]).genre)
        XCTAssertEqual(TrackMetadata(tags: ["Genre": ["Pop"]]).genre, "Pop")
    }

    func testNewTracksDoNotStoreLyricsTheirTagsHold() {
        let metadata = TrackMetadata(tags: ["LYRICS": ["Words"], "ID3/USLT": ["Words"]])
        let track = LocalTrack(
            filename: "a.mp3", title: "A", artist: nil, album: nil, lyrics: "Words", metadata: metadata)
        XCTAssertNil(track.lyrics)
        XCTAssertEqual(track.metadata?.tags.keys.sorted(), ["LYRICS"])
        let untagged = LocalTrack(filename: "b.mp3", title: "B", artist: nil, album: nil, lyrics: "Other")
        XCTAssertEqual(untagged.lyrics, "Other")
    }

    func testSavedLibrariesAreCompactedOnce() throws {
        let track = LocalTrack(
            id: "a", filename: "a.mp3", title: "A", artist: "Band", album: "One",
            metadata: TrackMetadata(tags: ["ARTIST": ["Band"], "LYRICS": ["Words"]]))
        // A library saved by an older version, with format copies and lyrics stored twice.
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(LocalLibraryIndex(tracks: [track])))
                as? [String: Any])
        var tracks = try XCTUnwrap(json["tracks"] as? [[String: Any]])
        var metadata = try XCTUnwrap(tracks[0]["metadata"] as? [String: Any])
        metadata["tags"] = ["ARTIST": ["Band"], "ID3/TPE1": ["Band"], "LYRICS": ["Words"]]
        tracks[0]["metadata"] = metadata
        tracks[0]["lyrics"] = "Words"
        json["tracks"] = tracks
        var index = try JSONDecoder().decode(
            LocalLibraryIndex.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(index.tracks[0].lyrics, "Words")

        XCTAssertTrue(index.compact())
        XCTAssertNil(index.tracks[0].lyrics)
        XCTAssertEqual(index.tracks[0].metadata?.tags.keys.sorted(), ["ARTIST", "LYRICS"])
        XCTAssertFalse(index.compact())
    }

    func testTracksVersionChangesWithSongsOnly() {
        var index = LocalLibraryIndex(tracks: [
            LocalTrack(id: "a", filename: "a.mp3", title: "A", artist: nil, album: nil)
        ])
        let version = index.tracksVersion
        index.addFolder(LinkedFolder(id: "f", name: "Music", bookmark: Data()))
        XCTAssertEqual(index.tracksVersion, version)
        index.append(LocalTrack(id: "b", filename: "b.mp3", title: "B", artist: nil, album: nil))
        XCTAssertNotEqual(index.tracksVersion, version)
    }

    func testCatalogSortsAlbumsAndFindsTheirYearInAnySong() {
        let index = LocalLibraryIndex(tracks: [
            LocalTrack(
                id: "1", filename: "1.mp3", title: "Zeta", artist: "Band", album: "Old", track: 1,
                added: Date(timeIntervalSince1970: 10)),
            LocalTrack(
                id: "2", filename: "2.mp3", title: "Alpha", artist: "Band", album: "Old", track: 2,
                added: Date(timeIntervalSince1970: 20), metadata: TrackMetadata(tags: ["DATE": ["1999"]])),
            LocalTrack(
                id: "3", filename: "3.mp3", title: "Middle", artist: "Other", album: "New",
                added: Date(timeIntervalSince1970: 30)),
        ])
        let catalog = LibraryCatalog(index: index, songOrder: .title, reversed: false)
        XCTAssertEqual(catalog.albums.map(\.name), ["New", "Old"])
        XCTAssertEqual(catalog.newestAlbums.map(\.name), ["New", "Old"])
        XCTAssertEqual(catalog.songs.map(\.title), ["Alpha", "Middle", "Zeta"])
        XCTAssertEqual(catalog.artists.map(\.name), ["Band", "Other"])
        XCTAssertEqual(catalog.albumsByID[catalog.albums[1].id]?.year, 1999)
        XCTAssertEqual(catalog.songsByID["3"]?.title, "Middle")

        let reversed = LibraryCatalog(index: index, songOrder: .title, reversed: true)
        XCTAssertEqual(reversed.songs.map(\.title), ["Zeta", "Middle", "Alpha"])
    }

    func testArtistsAreFoundByNameInAnyCase() {
        let index = LocalLibraryIndex(tracks: [
            LocalTrack(filename: "a.mp3", title: "A", artist: "Björk", album: "One"),
            LocalTrack(filename: "b.mp3", title: "B", artist: "The Band", album: "Two"),
        ])
        let catalog = LibraryCatalog(index: index, songOrder: .title, reversed: false)
        XCTAssertEqual(catalog.artist(named: "BJÖRK")?.name, "Björk")
        XCTAssertEqual(catalog.artist(named: "the band")?.name, "The Band")
        XCTAssertNil(catalog.artist(named: "Band"))
    }

    func testRenamedAlbumsAndArtistsAreFollowed() {
        func catalog(_ tracks: [(id: String, artist: String, album: String)]) -> LibraryCatalog {
            LibraryCatalog(
                index: LocalLibraryIndex(
                    tracks: tracks.map {
                        LocalTrack(
                            id: $0.id, filename: "\($0.id).mp3", title: $0.id, artist: $0.artist, album: $0.album)
                    }), songOrder: .title, reversed: false)
        }
        func album(_ name: String, in catalog: LibraryCatalog) -> String? {
            catalog.albums.first { $0.name == name }?.id
        }
        let old = catalog([("1", "Band", "One"), ("2", "Band", "One"), ("3", "Solo", "Three")])

        // One song moved: the album is still there.
        XCTAssertEqual(
            catalog([("1", "Band", "Uno"), ("2", "Band", "One"), ("3", "Solo", "Three")]).renames(since: old), [:])
        // All of them did, so it's the same album by another name.
        let renamed = catalog([("1", "Band", "Uno"), ("2", "Band", "Uno"), ("3", "Solo", "Three")])
        XCTAssertEqual(renamed.renames(since: old), [album("One", in: old)!: album("Uno", in: renamed)!])
        // An artist's new name changes their albums' IDs too.
        let artist = catalog([("1", "The Band", "One"), ("2", "The Band", "One"), ("3", "Solo", "Three")])
        XCTAssertEqual(
            artist.renames(since: old),
            [
                old.artist(named: "Band")!.id: artist.artist(named: "The Band")!.id,
                album("One", in: old)!: album("One", in: artist)!,
            ])
        // Split up or removed, there's nothing to follow.
        XCTAssertEqual(catalog([("1", "A", "X"), ("2", "B", "Y"), ("3", "Solo", "Three")]).renames(since: old), [:])
        XCTAssertEqual(catalog([("3", "Solo", "Three")]).renames(since: old), [:])
        XCTAssertEqual(old.renames(since: LibraryCatalog()), [:])
    }
}
