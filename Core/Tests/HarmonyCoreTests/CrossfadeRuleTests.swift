import Foundation
import XCTest

@testable import HarmonyCore

final class CrossfadeRuleTests: XCTestCase {
    private func song(_ album: String?, track: Int?, disc: Int? = nil) throws -> Song {
        var fields: [String: Any] = ["id": UUID().uuidString, "title": "Song"]
        fields["albumId"] = album
        fields["track"] = track
        fields["discNumber"] = disc
        return try JSONDecoder().decode(Song.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testTheNextTrackOfTheSameAlbumContinuesIt() throws {
        XCTAssertTrue(try song("a", track: 4).continuesAlbum(from: try song("a", track: 3)))
        XCTAssertTrue(try song("a", track: 1, disc: 2).continuesAlbum(from: try song("a", track: 12, disc: 1)))
    }

    func testOtherSongsDoNot() throws {
        XCTAssertFalse(try song("a", track: 5).continuesAlbum(from: try song("a", track: 3)))
        XCTAssertFalse(try song("a", track: 3).continuesAlbum(from: try song("a", track: 4)))
        XCTAssertFalse(try song("b", track: 4).continuesAlbum(from: try song("a", track: 3)))
        XCTAssertFalse(try song("a", track: nil).continuesAlbum(from: try song("a", track: 3)))
        XCTAssertFalse(try song(nil, track: 4).continuesAlbum(from: try song(nil, track: 3)))
        XCTAssertFalse(try song("a", track: 2, disc: 2).continuesAlbum(from: try song("a", track: 9, disc: 1)))
    }
}
