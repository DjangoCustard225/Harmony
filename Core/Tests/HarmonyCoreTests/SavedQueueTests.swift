import XCTest
@testable import HarmonyCore

final class SavedQueueTests: XCTestCase {
    private let songs = (1...5).map { number in
        // Songs are only made by decoding outside HarmonyCore.
        try! JSONDecoder().decode(Song.self, from: Data(#"{"id":"\#(number)","title":"Song \#(number)"}"#.utf8))
    }
    private func library(without missing: Set<String> = []) -> (String) -> Song? {
        { id in missing.contains(id) ? nil : self.songs.first { $0.id == id } }
    }

    func testRestoresOrderPositionAndModes() throws {
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 2)
        queue.repeatMode = .all
        let saved = try JSONDecoder().decode(
            PlaybackQueue.Saved.self, from: JSONEncoder().encode(queue.saved))
        let restored = try XCTUnwrap(PlaybackQueue(saved, song: library()))
        XCTAssertEqual(restored.songs.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(restored.current?.id, "3")
        XCTAssertEqual(restored.repeatMode, .all)
    }

    func testShuffleKeepsTheUnshuffledOrder() throws {
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 0, shuffle: true)
        var restored = try XCTUnwrap(PlaybackQueue(queue.saved, song: library()))
        XCTAssertEqual(restored.songs.map(\.id), queue.songs.map(\.id))
        XCTAssertTrue(restored.shuffled)
        restored.toggleShuffle()
        XCTAssertEqual(restored.songs.map(\.id), ["1", "2", "3", "4", "5"])
    }

    func testMissingCurrentSongGivesWayToTheNextOne() throws {
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        let restored = try XCTUnwrap(PlaybackQueue(queue.saved, song: library(without: ["2", "4"])))
        XCTAssertEqual(restored.songs.map(\.id), ["1", "3", "5"])
        XCTAssertEqual(restored.current?.id, "3")
    }

    func testMissingSongsAtTheEndLeaveTheLastOne() throws {
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 3)
        let restored = try XCTUnwrap(PlaybackQueue(queue.saved, song: library(without: ["4", "5"])))
        XCTAssertEqual(restored.current?.id, "3")
        XCTAssertNil(PlaybackQueue(queue.saved, song: { _ in nil }))
    }
}
