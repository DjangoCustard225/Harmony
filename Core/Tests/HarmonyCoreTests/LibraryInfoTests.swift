import XCTest
@testable import HarmonyCore

final class LibraryInfoTests: XCTestCase {
    private let day: TimeInterval = 86400

    private func album(_ name: String, by artist: String, songs: String) throws -> Album {
        try JSONDecoder().decode(
            Album.self,
            from: Data(
                #"{"id":"\#(name)","name":"\#(name)","artist":"\#(artist)","releaseTypes":[],"isCompilation":false,"song":[\#(songs)]}"#
                    .utf8)
        )
    }

    func testListsEachArtistAndAlbumOnceNewestFirst() throws {
        let albums = [
            try album(
                "New", by: "Björk",
                songs: #"{"id":"1","title":"A","artist":"Guest","album":"New"},{"id":"2","title":"B","album":"New"}"#),
            try album("Old", by: "BJORK", songs: #"{"id":"3","title":"C","artist":"BJORK","album":"Old"}"#),
        ]
        let info = LibraryInfo(songs: albums.flatMap(\.songs), newestAlbums: albums)
        XCTAssertEqual(info.artistKeys, ["bjork", "guest"])
        XCTAssertEqual(info.albumKeys, ["bjork\nnew", "bjork\nold"])
        let names = info.items.map {
            switch $0 {
            case .artist(let name): name
            case .album(let album): album.name
            }
        }
        XCTAssertEqual(names, ["Björk", "New", "Old"])
    }

    func testMusicWithoutNamesIsNotLookedUp() {
        XCTAssertNil(AlbumName(name: nil, artist: "Someone"))
        XCTAssertNil(AlbumName(name: "Album", artist: ""))
    }

    func testUnusedInfoIsClearedAfterAWeek() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func review(_ since: Date?, needed: Bool = false) -> SavedInfoReview {
            SavedInfoReview(unusedSince: since, isNeeded: needed, now: now)
        }
        XCTAssertEqual(review(nil), .keep(since: now))
        let recent = now.addingTimeInterval(-6 * day), old = now.addingTimeInterval(-8 * day)
        XCTAssertEqual(review(recent), .keep(since: recent))
        XCTAssertEqual(review(old), .clear)
        // Music that came back is kept, and gets a whole week the next time.
        XCTAssertEqual(review(old, needed: true), .keep(since: nil))
        // The clock was set back meanwhile.
        XCTAssertEqual(review(now.addingTimeInterval(day)), .keep(since: now))
    }

    func testAllowanceComesBackEachDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var allowance = DailyAllowance(limit: 2)
        XCTAssertEqual((0..<3).map { _ in allowance.take(now: now) }, [true, true, false])
        XCTAssertTrue(allowance.take(now: now.addingTimeInterval(day)))
        XCTAssertEqual(allowance.used, 1)
    }

    func testAnotherEditionsMovingCoverBringsItsPage() throws {
        var plain = AlbumPage(), moving = AlbumPage()
        plain.address = URL(string: "https://music.apple.com/us/album/1")
        moving.address = URL(string: "https://music.apple.com/us/album/2")
        XCTAssertEqual(plain.filled(from: moving).address, plain.address)
        moving.motion = try JSONDecoder().decode(
            AlbumMotion.self,
            from: Data(#"{"tall":{"still":"https://example.com/s.jpg","sizes":"https://example.com/v.m3u8"}}"#.utf8))
        XCTAssertEqual(plain.filled(from: moving).address, moving.address)
        // Pages saved by earlier versions have no address.
        XCTAssertNil(try JSONDecoder().decode(AlbumPage.self, from: Data("{}".utf8)).address)
    }
}
