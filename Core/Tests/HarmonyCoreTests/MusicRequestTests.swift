import XCTest
@testable import HarmonyCore

final class MusicRequestTests: XCTestCase {
    private func finder() -> MusicFinder {
        func track(_ title: String, _ artist: String, _ album: String, genre: String = "Rock") -> LocalTrack {
            LocalTrack(
                filename: "\(artist) \(title).mp3", title: title, artist: artist, album: album,
                metadata: TrackMetadata(tags: [
                    "TITLE": [title], "ARTIST": [artist], "ALBUM": [album], "GENRE": [genre],
                ]))
        }
        let index = LocalLibraryIndex(tracks: [
            track("Yellow", "Coldplay", "Parachutes"), track("Sparks", "Coldplay", "Parachutes"),
            track("Yellow", "Kaiser Chiefs", "Off With Their Heads"),
            track("Stand by Me", "Ben E. King", "Don't Play That Song", genre: "Soul"),
            track("Hanging by a Moment (2005 Remaster)", "Lifehouse", "No Name Face"),
            track("Back in Black", "AC/DC", "Back in Black", genre: "Hard Rock"),
            track("Halo", "Beyoncé", "I Am... Sasha Fierce", genre: "Pop"),
            track("One Kiss", "Calvin Harris & Dua Lipa", "One Kiss", genre: "Dance"),
            track("Come Together", "The Beatles", "Abbey Road"), track("Shiver", "Ed Sheeran", "÷", genre: "Pop"),
        ])
        let catalog = LibraryCatalog(index: index, songOrder: .title, reversed: false)
        return MusicFinder(
            songs: catalog.songs, albums: catalog.albums, artists: catalog.artists, genres: catalog.genres,
            playlists: [Playlist(name: "Road Trip"), Playlist(name: "Sunday Morning")])
    }

    /// The best match, such as "song Yellow, Coldplay".
    private func best(_ matches: [MusicMatch]) -> String? {
        matches.first.map { match in
            let kind = match.id.prefix { $0 != ":" }
            return "\(kind) \(match.title)" + (match.artistName.map { ", \($0)" } ?? "")
        }
    }
    private func heard(_ phrase: String) -> String? { best(finder().matches(for: phrase)) }

    func testPhrasesFindWhatTheyName() {
        XCTAssertEqual(heard("Coldplay"), "artist Coldplay")
        XCTAssertEqual(heard("Yellow by Coldplay"), "song Yellow, Coldplay")
        XCTAssertEqual(heard("the song yellow by kaiser chiefs"), "song Yellow, Kaiser Chiefs")
        XCTAssertEqual(heard("Parachutes"), "album Parachutes, Coldplay")
        XCTAssertEqual(heard("the album Parachutes by Coldplay"), "album Parachutes, Coldplay")
        XCTAssertEqual(heard("songs by Coldplay"), "artist Coldplay")
        XCTAssertEqual(heard("some Coldplay songs"), "artist Coldplay")
        XCTAssertEqual(heard("my road trip playlist"), "playlist Road Trip")
        XCTAssertEqual(heard("playlist Sunday Morning"), "playlist Sunday Morning")
        XCTAssertEqual(heard("some soul music"), "genre Soul")
        XCTAssertEqual(heard("Sparks from Parachutes"), "song Sparks, Coldplay")
        XCTAssertEqual(heard("Beatles"), "artist The Beatles")
    }

    func testTitlesHoldingSmallWordsStayWhole() {
        XCTAssertEqual(heard("Stand by Me"), "song Stand by Me, Ben E. King")
        XCTAssertEqual(heard("Stand by Me by Ben E King"), "song Stand by Me, Ben E. King")
        XCTAssertEqual(
            heard("Hanging by a Moment by Lifehouse"), "song Hanging by a Moment (2005 Remaster), Lifehouse")
    }

    func testSpellingFollowsSpeech() {
        XCTAssertEqual(heard("beyonce"), "artist Beyoncé")
        XCTAssertEqual(heard("acdc"), "artist AC/DC")
        XCTAssertEqual(heard("AC DC"), "artist AC/DC")
        XCTAssertEqual(heard("cold play"), "artist Coldplay")
        XCTAssertEqual(heard("Life House"), "artist Lifehouse")
        // One wrong letter.
        XCTAssertEqual(heard("Koldplay"), "artist Coldplay")
        XCTAssertEqual(heard("the song One Kiss by Dua Lipa"), "song One Kiss, Calvin Harris & Dua Lipa")
        XCTAssertEqual(heard("÷"), "album ÷, Ed Sheeran")
    }

    func testGeneralRequests() {
        for phrase in ["music", "some music", "play something"] { XCTAssertEqual(heard(phrase), "anything Music") }
        for phrase in ["my music", "all my songs", "everything"] {
            XCTAssertEqual(heard(phrase), "everything All Songs", phrase)
        }
        for phrase in ["my favourite songs", "favorites", "my liked songs"] {
            XCTAssertEqual(heard(phrase), "favorites Favorite Songs", phrase)
        }
    }

    func testNothingUnrelatedPlays() {
        XCTAssertNil(heard("Taylor Swift"))
        XCTAssertNil(heard("Yellow by Taylor Swift"))
        XCTAssertNil(heard("xylophone"))
        let empty = MusicFinder(songs: [], albums: [], artists: [], genres: [], playlists: [])
        XCTAssertNil(best(empty.matches(for: "Yellow")))
    }

    func testRequestsInParts() {
        func found(_ request: MusicRequest) -> String? { best(finder().matches(for: request)) }
        XCTAssertEqual(found(MusicRequest(kind: .song, name: "Yellow", artist: "Coldplay")), "song Yellow, Coldplay")
        XCTAssertEqual(found(MusicRequest(kind: .song, name: "Back in Black")), "song Back in Black, AC/DC")
        XCTAssertEqual(found(MusicRequest(kind: .album, name: "Back in Black")), "album Back in Black, AC/DC")
        XCTAssertEqual(found(MusicRequest(kind: .any, artist: "Coldplay")), "artist Coldplay")
        XCTAssertEqual(
            found(MusicRequest(kind: .song, artist: "Coldplay", album: "Parachutes")), "album Parachutes, Coldplay")
        XCTAssertEqual(found(MusicRequest(genre: "soul")), "genre Soul")
        XCTAssertEqual(found(MusicRequest()), "anything Music")
        // Siri took a song for an album.
        XCTAssertEqual(found(MusicRequest(kind: .album, name: "Sparks")), "song Sparks, Coldplay")
        XCTAssertNil(found(MusicRequest(kind: .playlist, name: "Gym")))
    }
}
