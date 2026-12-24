import XCTest

@testable import HarmonyCore

final class FavoritesTests: XCTestCase {
    func testToggleKeepsEachKindApartAndInOrder() throws {
        var favorites = Favorites()
        favorites.toggle("a", as: .album)
        favorites.toggle("b", as: .album)
        favorites.toggle("a", as: .artist)
        favorites.toggle("a", as: .song)
        XCTAssertEqual(favorites.songs, ["a"])
        XCTAssertEqual(favorites.albums, ["a", "b"])
        XCTAssertTrue(favorites.contains("a", as: .artist))
        XCTAssertFalse(favorites.contains("a", as: .playlist))
        favorites.toggle("a", as: .album)
        XCTAssertEqual(favorites.albums, ["b"])
        let restored = try JSONDecoder().decode(Favorites.self, from: JSONEncoder().encode(favorites))
        XCTAssertEqual(restored, favorites)
        // Saved before songs could be favorites.
        let old = try JSONDecoder().decode(Favorites.self, from: Data(#"{"albums":["x"]}"#.utf8))
        XCTAssertEqual(old.albums, ["x"])
        XCTAssertTrue(old.songs.isEmpty)
        XCTAssertTrue(try JSONDecoder().decode(Favorites.self, from: Data("{}".utf8)).isEmpty)
    }
}
