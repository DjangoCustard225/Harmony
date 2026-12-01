import XCTest

@testable import HarmonyCore

final class FolderPlaylistTests: XCTestCase {
    func testSongsGroupByTheFolderTheyAreIn() {
        let groups = FolderPlaylists.groups([
            "Salsa Clasica/b.mp3", "Jose Jose/a.mp3", "loose.mp3", "Salsa Clasica/a.mp3",
            "Album/CD 2/x.flac", "Album/Disc1/y.flac", "Artist/Album/z.m4a",
        ])
        XCTAssertEqual(groups.map(\.folder), ["Album", "Artist/Album", "Jose Jose", "", "Salsa Clasica"])
        XCTAssertEqual(groups.first?.paths, ["Album/CD 2/x.flac", "Album/Disc1/y.flac"])
        XCTAssertEqual(groups.last?.paths, ["Salsa Clasica/a.mp3", "Salsa Clasica/b.mp3"])
    }

    func testNamesComeFromTheFolder() {
        XCTAssertEqual(FolderPlaylists.name(of: "", in: "Music"), "Music")
        XCTAssertEqual(FolderPlaylists.name(of: "Artist/Album", in: "Music"), "Album")
        XCTAssertEqual(FolderPlaylists.folder(of: "CD1/a.mp3"), "")
        XCTAssertEqual(FolderPlaylists.folder(of: "CDs/a.mp3"), "CDs")
        XCTAssertEqual(FolderPlaylists.folder(of: "Disc - 2/a.mp3"), "")
    }
}
