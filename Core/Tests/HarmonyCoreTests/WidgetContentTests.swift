import XCTest
@testable import HarmonyCore

final class WidgetContentTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)
    private func song(_ elapsed: Double, at offset: Double = 0, playing: Bool = true) -> WidgetContent {
        WidgetContent(
            nowPlaying: .init(
                title: "Song", artist: "Artist", album: nil, cover: "a.jpg", duration: 200, elapsed: elapsed,
                date: start.addingTimeInterval(offset), isPlaying: playing))
    }

    func testLinksSurviveTheirAddress() {
        // Album and artist IDs hold spaces, colons and any letters.
        for link: WidgetLink in [.player, .album("6:björk5:a&b=c"), .artist("4:a/b?"), .playlist("x y+z")] {
            XCTAssertEqual(WidgetLink(link.url), link)
        }
        XCTAssertNil(WidgetLink(URL(string: "harmony://album")!))
        XCTAssertNil(WidgetLink(URL(fileURLWithPath: "/song.mp3")))
    }

    func testPlayingOnDoesNotCountAsAChangeButSeekingDoes() {
        XCTAssertTrue(song(10).playerLooksLike(song(40, at: 30)))
        XCTAssertFalse(song(10).playerLooksLike(song(90, at: 30)))
        XCTAssertFalse(song(10).playerLooksLike(song(10, playing: false)))
        XCTAssertTrue(song(10, playing: false).playerLooksLike(song(10, at: 500, playing: false)))
        XCTAssertFalse(song(10).playerLooksLike(WidgetContent()))
    }

    func testProgressBarSpanCoversTheWholeSong() {
        let span = song(50).nowPlaying?.span
        XCTAssertEqual(span?.lowerBound, start.addingTimeInterval(-50))
        XCTAssertEqual(span?.upperBound, start.addingTimeInterval(150))
        XCTAssertNil(song(50, playing: false).nowPlaying?.span)
        XCTAssertNil(song(200).nowPlaying?.span)
        XCTAssertEqual(song(50).nowPlaying?.progress, 0.25)
    }

    func testSavesAndLoads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var content = song(5)
        content.recent = [.init(title: "Album", subtitle: "Artist", cover: "b.jpg", link: .album("id"))]
        try content.save(to: folder)
        XCTAssertEqual(WidgetContent.load(from: folder), content)
        XCTAssertEqual(content.covers, ["a.jpg", "b.jpg"])
        XCTAssertEqual(WidgetContent.load(from: folder.appendingPathComponent("none")), WidgetContent())
    }
}
