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
        XCTAssertEqual(listing.subfolders.map(\.songCount), [2, 3])
        XCTAssertEqual(listing.songIDs, ["loose"])
        XCTAssertEqual(listing.allSongIDs, ["loose", "a2", "a10", "bnote", "b1", "b2"])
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
        XCTAssertEqual(listing.allSongIDs, ["bnote", "b1", "b2"])
    }

    func testSimilarlyNamedFolderIsNotIncluded() {
        let listing = FolderListing(files: files + [("x", "Album AB/x.flac")], at: "Album A")
        XCTAssertEqual(listing.songIDs, ["a2", "a10"])
    }
}
