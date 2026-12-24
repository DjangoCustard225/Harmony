import XCTest

@testable import HarmonyCore

final class DiscographyTests: XCTestCase {
    private func track(
        _ album: String, by albumArtist: String = "A", artist: String? = nil, tags: [String: [String]] = [:],
        edits: TrackEdits? = nil
    ) -> LocalTrack {
        LocalTrack(
            filename: "\(album).flac", title: "Song", artist: artist ?? albumArtist, album: album,
            albumArtist: albumArtist, metadata: TrackMetadata(tags: tags), edits: edits)
    }

    private func shelves(_ tracks: [LocalTrack]) throws -> Discography {
        let albums = LocalLibraryIndex(tracks: tracks).albums
        let artist = try XCTUnwrap(LocalLibraryIndex.artists(from: albums).first { $0.name == "A" })
        return Discography(of: artist, in: albums)
    }

    func testSortsAlbumsOntoShelvesNewestFirst() throws {
        let shelves = try shelves([
            track("Old", tags: ["DATE": ["2018"]]),
            track("Undated"),
            track("New", tags: ["DATE": ["2020-09-18"]]),
            track("Song", tags: ["RELEASETYPE": ["Single"], "DATE": ["2020-11"]]),
            track("Song - Single", tags: ["DATE": ["2019"]]),
            track("Short EP", tags: ["DATE": ["2017"]]),
            track("Best Of", tags: ["MUSICBRAINZ_ALBUMTYPE": ["album; compilation"], "DATE": ["2022"]]),
            track("Hits", tags: ["COMPILATION": ["1"], "DATE": ["2021"]]),
            track("Guest", by: "B", artist: "B feat. A & C", tags: ["DATE": ["2025"]]),
            track("Other", by: "B", tags: ["DATE": ["2025"]]),
        ])
        XCTAssertEqual(shelves.albums.map(\.name), ["New", "Old", "Undated"])
        XCTAssertEqual(shelves.singles.map(\.name), ["Song", "Song - Single", "Short EP"])
        XCTAssertEqual(shelves.compilations.map(\.name), ["Best Of", "Hits"])
        XCTAssertEqual(shelves.appearsOn.map(\.name), ["Guest"])
        XCTAssertEqual(shelves.latest?.name, "Song")
        // The artist's own songs come before the ones they appear on, and other artists' are left out.
        XCTAssertEqual(shelves.songs.map(\.album), shelves.own.map(\.name) + ["Guest"])
        XCTAssertEqual(
            shelves.own.map(\.name),
            ["Best Of", "Hits", "Song", "New", "Song - Single", "Old", "Short EP", "Undated"])
    }

    func testReleaseDatesReadWhatTheTagSays() {
        XCTAssertEqual(ReleaseDate(tag: "2020-09-18T07:00:00Z"), ReleaseDate(year: 2020, month: 9, day: 18))
        XCTAssertEqual(ReleaseDate(tag: "2020-09"), ReleaseDate(year: 2020, month: 9))
        XCTAssertEqual(ReleaseDate(tag: "2020-00-00"), ReleaseDate(year: 2020))
        XCTAssertNil(ReleaseDate(tag: "0000"))
        XCTAssertNil(ReleaseDate(tag: "unknown"))
        let reissue = track("X", tags: ["ORIGINALDATE": ["1975-03-01"], "DATE": ["2011"]])
        XCTAssertEqual(reissue.released, ReleaseDate(year: 1975, month: 3, day: 1))
        var edits = TrackEdits()
        edits.year = 1999
        let edited = track("X", tags: ["DATE": ["2020-09-18"]], edits: edits)
        XCTAssertEqual(edited.released, ReleaseDate(year: 1999))
    }

    func testCreditsNameGuestsButKeepBandNamesWhole() {
        XCTAssertEqual(ArtistCredits.names("Zoë; Bob"), ["zoe; bob", "zoe", "bob"])
        XCTAssertTrue(ArtistCredits.names("A (feat. B, C & D)").isSuperset(of: ["a", "b", "c", "d"]))
        XCTAssertEqual(ArtistCredits.names("Earth, Wind & Fire"), ["earth, wind & fire"])
        XCTAssertEqual(ArtistCredits.names("Daft Punk"), ["daft punk"])
    }

    func testChartsFindSongsAndArtistsInTheLibrary() {
        let library = [
            track("X").song(title: "Get Lucky"), track("X").song(title: "One More Time - 2011 Remaster"),
            track("X").song(title: "???"), track("X").song(title: "Not Charted"),
        ]
        let charts = ArtistCharts(
            songs: ["One More Time", "Get Lucky (feat. Pharrell Williams)", "Get Lucky", "Missing", "???"],
            similar: ["Justice", "Air", "JUSTICE"])
        XCTAssertEqual(
            charts.songs(in: library).map(\.title), ["One More Time - 2011 Remaster", "Get Lucky", "???"])
        let artists = [Artist(id: "1", name: "Air"), Artist(id: "2", name: "Justice")]
        XCTAssertEqual(charts.similar(in: artists).map(\.id), ["2", "1"])
    }

    func testGenresCountAlbumsAndJoinSpellings() {
        let index = LocalLibraryIndex(tracks: [
            track("One", tags: ["GENRE": ["Rock", "Pop"]]), track("Two", tags: ["GENRE": ["rock"]]),
            track("Three", tags: ["GENRE": ["Jazz"]]), track("Four"),
        ])
        let genres = LibraryCatalog(index: index, songOrder: .title, reversed: false).genres
        XCTAssertEqual(genres.map { $0.name.lowercased() }, ["rock", "jazz", "pop"])
        XCTAssertEqual(genres.map(\.albumIDs.count), [2, 1, 1])
    }
}

extension LocalTrack {
    fileprivate func song(title: String) -> Song {
        LocalTrack(filename: filename, title: title, artist: song.artist, album: song.album).song
    }
}
