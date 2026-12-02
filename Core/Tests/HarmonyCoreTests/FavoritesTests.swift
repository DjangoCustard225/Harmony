import XCTest

@testable import HarmonyCore

final class FavoritesTests: XCTestCase {
    func testToggleKeepsEachKindApartAndInOrder() throws {
        var favorites = Favorites()
        favorites.toggle("a", as: .album)
        favorites.toggle("b", as: .album)
        favorites.toggle("a", as: .artist)
        XCTAssertEqual(favorites.albums, ["a", "b"])
        XCTAssertTrue(favorites.contains("a", as: .artist))
        XCTAssertFalse(favorites.contains("a", as: .playlist))
        favorites.toggle("a", as: .album)
        XCTAssertEqual(favorites.albums, ["b"])
        let restored = try JSONDecoder().decode(Favorites.self, from: JSONEncoder().encode(favorites))
        XCTAssertEqual(restored, favorites)
        XCTAssertTrue(try JSONDecoder().decode(Favorites.self, from: Data("{}".utf8)).isEmpty)
    }
}
