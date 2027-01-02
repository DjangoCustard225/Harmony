import XCTest

@testable import HarmonyCore

final class FolderListingTests: XCTestCase {
    private let files: [(id: String, path: String)] = [
        ("a10", "Album A/10 Ten.flac"),
        ("a2", "Album A/2 Two.flac"),
        ("loose", "loose.mp3"),
        ("b1", "Album B/Disc 1/01.flac"),
        ("b2", "Album B/Disc 2/01.flac"),
        ("bnote", "Album B/bonus.m4a"),
    ]

    func testRootListsFoldersAndLooseSongs() {
        let listing = FolderListing(files: files, at: "")
        XCTAssertEqual(listing.subfolders.map(\.name), ["Album A", "Album B"])
        XCTAssertEqual(listing.subfolders.map(\.songIDs.count), [2, 3])
        XCTAssertEqual(listing.songIDs, ["loose"])
        XCTAssertFalse(listing.isEmpty)
        XCTAssertTrue(FolderListing(files: files, at: "Album C").isEmpty)
    }

    func testSongsSortLikeFiles() {
        let listing = FolderListing(files: files, at: "Album A")
        XCTAssertTrue(listing.subfolders.isEmpty)
        XCTAssertEqual(listing.songIDs, ["a2", "a10"])
    }

    func testNestedFolders() {
        let listing = FolderListing(files: files, at: "Album B")
        XCTAssertEqual(listing.subfolders.map(\.path), ["Album B/Disc 1", "Album B/Disc 2"])
        XCTAssertEqual(listing.songIDs, ["bnote"])
    }

    func testAllSongsFollowTheFoldersInOrder() {
        XCTAssertEqual(
            FolderListing(files: files, at: "").allSongIDs, ["a2", "a10", "b1", "b2", "bnote", "loose"])
        XCTAssertEqual(FolderListing(files: files, at: "Album B").allSongIDs, ["b1", "b2", "bnote"])
        XCTAssertEqual(FolderListing(files: files, at: "Album C").allSongIDs, [])
    }

    func testSimilarlyNamedFolderIsNotIncluded() {
        let listing = FolderListing(files: files + [("x", "Album AB/x.flac")], at: "Album A")
        XCTAssertEqual(listing.songIDs, ["a2", "a10"])
    }
}
