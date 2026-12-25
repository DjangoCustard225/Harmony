import XCTest
@testable import HarmonyCore

final class QueueAndLyricsTests: XCTestCase {
    func testSynchronizedLyricsFollowTheOffset() {
        let lines = [LyricLine(start: 1000, value: "First"), LyricLine(start: 2000, value: " Second ")]
        let early = StructuredLyrics(synced: true, offset: 100, line: lines).cues
        XCTAssertEqual(early.map(\.text), ["First", "Second"])
        XCTAssertEqual(early[0].start, 0.9, accuracy: 0.001)
        XCTAssertEqual(early[0].end, 1.9, accuracy: 0.001)
        XCTAssertEqual(early[1].end, .infinity)
        XCTAssertNil(early.index(at: 0.7))
        XCTAssertEqual(early.index(at: 0.73), 0)
        XCTAssertEqual(early.index(at: 60), 1)
        XCTAssertNil(early.index(at: .nan))
        let late = StructuredLyrics(synced: true, offset: -100, line: lines).cues
        XCTAssertNil(late.index(at: 0.9))
        XCTAssertEqual(late.index(at: 0.93), 0)
        XCTAssertEqual(StructuredLyrics(synced: true, offset: 5000, line: lines).cues.map(\.start), [0, 0])
        XCTAssertTrue(StructuredLyrics(line: [LyricLine(value: "Text")]).cues.isEmpty)
    }

    func testLongSilencesInLyricsBecomePauses() {
        func cues(_ lines: [(Double, String)]) -> [LyricCue] {
            StructuredLyrics(synced: true, line: lines.map { LyricLine(start: $0.0 * 1000, value: $0.1) }).cues
        }
        let song = cues([(6, "one"), (9, ""), (16, "two"), (18, ""), (19, "three"), (25, "")])
        XCTAssertEqual(song.map(\.text), [nil, "one", nil, "two", "three"])
        XCTAssertEqual(song[2], LyricCue(text: nil, start: 9, end: 16))
        XCTAssertEqual(song[2].progress(at: 12.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(song[2].progress(at: 100), 1)
        XCTAssertEqual(song[4].progress(at: 100), 1)
        // Notes and repeated empty lines are one pause, and a song that starts singing at once has none.
        XCTAssertEqual(
            cues([(0, "♪"), (0.9, "one"), (3, "♪ ♪"), (6, ""), (12, "two")]).map(\.text), ["one", nil, "two"])
        XCTAssertEqual(cues([(0, ""), (8, "one")]).map(\.text), [nil, "one"])
        XCTAssertTrue(cues([(1, ""), (9, "♪")]).isEmpty)
    }

    func testQueueBoundariesRepeatAndPlayNext() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        XCTAssertEqual(queue.current?.id, "2")
        queue.repeatMode = .one
        XCTAssertTrue(queue.advance(automatic: true)); XCTAssertEqual(queue.current?.id, "2")
        XCTAssertTrue(queue.advance()); XCTAssertEqual(queue.current?.id, "3")
        queue.repeatMode = .off
        XCTAssertFalse(queue.advance())
        queue.repeatMode = .all; XCTAssertTrue(queue.advance()); XCTAssertEqual(queue.current?.id, "1")
        queue.append([songs[2]], next: true)
        XCTAssertTrue(queue.advance()); XCTAssertEqual(queue.current?.id, "3")
        queue.replace([])
        XCTAssertNil(queue.current)
        XCTAssertFalse(queue.advance())
    }

    func testShuffleRetainsCurrentTrackAndRestoresOrder() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        queue.toggleShuffle()
        XCTAssertTrue(queue.shuffled); XCTAssertEqual(queue.current?.id, "2")
        XCTAssertEqual(Set(queue.songs.map(\.id)), Set(songs.map(\.id)))
        queue.toggleShuffle()
        XCTAssertFalse(queue.shuffled)
        XCTAssertEqual(queue.songs, songs)
        XCTAssertEqual(queue.index, 1)
    }

    func testPlayNextKeepsItsPlaceWhenShuffleToggles() throws {
        let songs = try decodeSongs()
        let extra = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"4","title":"Four"}"#.utf8))
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 0)
        queue.append([extra], next: true)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "4", "2", "3"])
        queue.toggleShuffle()
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1", "4", "2", "3"])

        queue.replace(songs, startingAt: 1)
        queue.toggleShuffle()
        queue.append([extra], next: true)
        XCTAssertEqual(queue.songs[1].id, "4")
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "4", "3"])
        XCTAssertEqual(queue.current?.id, "2")

        queue.toggleShuffle()
        queue.append([extra], next: false)
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "4", "3", "4"])
    }

    func testRemovingSongsKeepsPlaybackPosition() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        XCTAssertEqual(queue.remove(["1"]), .unchanged)
        XCTAssertEqual(queue.songs.map(\.id), ["2", "3"])
        XCTAssertEqual(queue.current?.id, "2")
        XCTAssertEqual(queue.remove(["2"]), .advanced)
        XCTAssertEqual(queue.current?.id, "3")
        XCTAssertEqual(queue.remove(["3"]), .ended)
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.remove(["3"]), .unchanged)

        queue.replace(songs, startingAt: 2)
        queue.repeatMode = .all
        XCTAssertEqual(queue.remove(["3"]), .advanced)
        XCTAssertEqual(queue.current?.id, "1")

        queue.replace(songs, startingAt: 2)
        queue.repeatMode = .off
        XCTAssertEqual(queue.remove(["3"]), .ended)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2"])
    }

    func testRemovalReplacesCopiesInPlace() throws {
        let songs = try decodeSongs()
        let kept = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"k","title":"Kept"}"#.utf8))
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        XCTAssertEqual(queue.remove([], replacements: ["2": kept]), .replaced)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "k", "3"])
        XCTAssertEqual(queue.current?.id, "k")
        XCTAssertEqual(queue.remove([], replacements: ["3": kept]), .unchanged)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "k", "k"])
        // The unshuffled order follows the same replacements.
        queue.toggleShuffle()
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1", "k", "k"])
    }

    func testPreviousWrapsOnlyWithRepeatAll() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs)
        XCTAssertFalse(queue.previous())
        XCTAssertEqual(queue.current?.id, "1")
        queue.repeatMode = .all
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current?.id, "3")
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current?.id, "2")
        queue.replace(Array(songs.prefix(1)))
        queue.repeatMode = .all
        XCTAssertFalse(queue.previous())
    }

    func testPlayNextKeepsTheOrderOfSeveralSongs() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs)
        queue.append(Array(songs.suffix(2)), next: true)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "3", "2", "3"])
        XCTAssertEqual(queue.upcoming.map(\.id), ["2", "3", "2", "3"])
        queue.append([], next: false)
        XCTAssertEqual(queue.songs.count, 5)
    }

    func testRemovingUpcomingSongsKeepsTheCurrentOne() throws {
        let songs = try decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        // Earlier songs and the current one can't be removed this way.
        queue.removeUpcoming(at: [0, 1, 7])
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "3"])
        queue.removeUpcoming(at: [2])
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2"])
        XCTAssertEqual(queue.current?.id, "2")
        XCTAssertTrue(queue.upcoming.isEmpty)

        // Shuffled: cleared songs don't come back when shuffle is turned off.
        queue.replace(songs, startingAt: 0, shuffle: true)
        XCTAssertEqual(queue.current?.id, "1")
        queue.clearUpcoming()
        XCTAssertEqual(queue.songs.map(\.id), ["1"])
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1"])
        XCTAssertEqual(queue.current?.id, "1")
    }

    func testMovingUpcomingSongs() throws {
        let songs = try decodeSongs() + decodeSongs()
        var queue = PlaybackQueue()
        queue.replace(songs, startingAt: 1)
        queue.moveUpcoming(from: 2, to: 5)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "1", "2", "3", "3"])
        queue.moveUpcoming(from: 4, to: 2)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "3", "1", "2", "3"])
        // The current song and earlier ones stay put, and so do moves outside the queue.
        queue.moveUpcoming(from: 1, to: 3)
        queue.moveUpcoming(from: 3, to: 0)
        queue.moveUpcoming(from: 3, to: 6)
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "3", "1", "2", "3"])
        XCTAssertEqual(queue.index, 1)

        // Moving songs while shuffled doesn't change the order shuffle returns to.
        queue.replace(try decodeSongs(), startingAt: 0, shuffle: true)
        queue.moveUpcoming(from: 1, to: 2)
        queue.toggleShuffle()
        XCTAssertEqual(queue.songs.map(\.id), ["1", "2", "3"])
    }

    private func decodeSongs() throws -> [Song] {
        try JSONDecoder().decode(
            [Song].self,
            from: Data(#"[{"id":"1","title":"One"},{"id":"2","title":"Two"},{"id":"3","title":"Three"}]"#.utf8))
    }

    func testWordsKeepTheirTimes() {
        let lyrics = EmbeddedLyrics.parse(
            "[offset:100]\n[00:12.00]<00:12.00> Hello <00:12.50> world <00:13.00>\n"
                + "[00:20.00]<00:20.00>Good<00:20.20>bye \n[00:21.00]<00:21.40>back<00:21.00>wards\n"
                + "[00:22.00][00:30.00]<00:22.00>Twice\n[00:31.00]Plain")
        let cues = lyrics.cues.filter { $0.text != nil }
        XCTAssertEqual(cues.map(\.text), ["Hello world", "Goodbye", "backwards", "Twice", "Twice", "Plain"])
        XCTAssertEqual(cues[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(cues[0].words[0].start, 11.9, accuracy: 0.001)
        XCTAssertEqual(cues[0].words[0].end, 12.4, accuracy: 0.001)
        XCTAssertEqual(cues[0].words[1].end, 12.9, accuracy: 0.001)
        XCTAssertEqual(cues[1].words.map(\.text), ["Good", "bye"])
        // Without a time for its end, the last word stops when the next line starts at the latest.
        XCTAssertEqual(cues[1].words[1].end, 20.7, accuracy: 0.001)
        XCTAssertTrue(cues[2...].allSatisfy(\.words.isEmpty))
        // The next line arrives after the last word, but no more than a second early.
        XCTAssertEqual(cues[1].arrival, 18.9, accuracy: 0.001)
        XCTAssertEqual(cues[2].arrival, 20.72, accuracy: 0.001)
    }

    func testWordTimesAreLeftOutOfSyncedLines() {
        let lyrics = EmbeddedLyrics.parse(
            "[00:12.00]<00:12.00> Hello <00:12.50> world <00:13.00>\n[00:14.00]<00:14.00>Good<00:14.20>bye <3 you>")
        XCTAssertTrue(lyrics.synced)
        XCTAssertEqual(lyrics.cues.compactMap(\.text), ["Hello world", "Goodbye <3 you>"])
    }
}
