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

    func testRenamedAlbumsAndArtistsStayFavorites() {
        var favorites = Favorites()
        for id in ["a", "b", "c"] { favorites.toggle(id, as: .album) }
        favorites.toggle("a", as: .artist)
        favorites.toggle("a", as: .song)
        XCTAssertFalse(favorites.follow(["x": "y"]))
        // "a" became an album that's already a favorite.
        XCTAssertTrue(favorites.follow(["a": "c"]))
        XCTAssertEqual(favorites.albums, ["c", "b"])
        XCTAssertEqual(favorites.artists, ["c"])
        XCTAssertEqual(favorites.songs, ["a"])
    }
}
