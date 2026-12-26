import XCTest
@testable import HarmonyCore

final class AlbumMotionTests: XCTestCase {
    private let list = URL(string: "https://mvod.itunes.apple.com/itunes-assets/v4/P9_default.m3u8")!

    func testClipsComeFromTheTopOfThePage() {
        func motion(_ top: String) -> AlbumMotion? {
            AlbumPage(
                inPage:
                    Data(
                        #"<script id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[{\#(top)}]}]}}]}</script>"#
                            .utf8)
            ).motion
        }
        let still = "https://is1-ssl.mzstatic.com/image/thumb/Video211/a.png"
        func clip(_ name: String, video: String) -> String {
            #"{"dictionary":{"\#(name)":{"previewFrame":{"bgColor":"245789","gradient":{"y2":0.29},"#
                + #""url":"\#(still)/{w}x{h}bb.{f}"},"video":"\#(video)"}}}"#
        }
        let found = motion(#""tallVideoArtwork":\#(clip("motionDetailTall", video: list.absoluteString))"#)
        XCTAssertNil(found?.square)
        XCTAssertEqual(found?.tall?.sizes, list)
        XCTAssertEqual(found?.tall?.still.absoluteString, still + "/1080x1440bb.jpg")
        XCTAssertNil(motion(#""videoArtwork":null"#))
        XCTAssertNil(
            motion(#""videoArtwork":\#(clip("motionDetailSquare", video: "https://example.com/a.m3u8"))"#))
        XCTAssertEqual(AlbumPage(inPage: Data("<html></html>".utf8)), AlbumPage())
    }

    func testAlbumPageHasStyledDescription() {
        func notes(_ text: String) -> String? {
            AlbumPage(
                inPage: Data(
                    (#"<script id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[{"#
                        + #""modalPresentationDescriptor":{"headerTitle":"Fallen","paragraphText":"\#(text)"}}]}]}}]}</script>"#)
                        .utf8)
            ).notes
        }
        let found = notes("Riffs &amp; ballads made <i>Fallen</i> a hit.<br>It’s <b>big</b>. ")
        XCTAssertEqual(
            found.map { StyledText(html: $0).runs },
            [
                .init(text: "Riffs & ballads made "), .init(text: "Fallen", italic: true),
                .init(text: " a hit.\n\nIt’s "), .init(text: "big", bold: true), .init(text: "."),
            ])
        XCTAssertNil(notes(" <i></i>"))
        let footer = AlbumPage(
            inPage: Data(
                (#"<script id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[{"title":"Fallen"}]},"#
                    + #"{"items":[{"id":"tracklist-footer - 1","description":"#
                    + #""March 4, 2003\n12 songs, 48 minutes\nA Wind-up release; ℗ 2003 The Bicycle Music Company"}]}]}}]}</script>"#)
                    .utf8))
        XCTAssertEqual(footer.released, Date(timeIntervalSince1970: 1_046_736_000))
        XCTAssertEqual(footer.copyright, "A Wind-up release; ℗ 2003 The Bicycle Music Company")
        XCTAssertEqual(StyledText(html: "</i>a &lt;b&gt; <i>b").plain, "a <b> b")
    }

    func testSearchPageListsAlbumsWithTheirArtists() {
        func item(_ kind: String, _ title: String, _ artists: [String], _ id: Int) -> String {
            let links = artists.map { #"{"title":"\#($0)"}"# }.joined(separator: ",")
            return #"{"titleLinks":[{"title":"\#(title)"}],"subtitleLinks":[\#(links)],"#
                + #""contentDescriptor":{"kind":"\#(kind)","url":"https://music.apple.com/us/album/x/\#(id)"}}"#
        }
        let top =
            #"{"title":"OCTANE","contentDescriptor":{"kind":"album","url":"https://music.apple.com/us/album/x/1"}}"#
        let shelf = [
            item("album", "OCTANE", ["Don Toliver"], 1), item("album", "OCTANE", ["Someone"], 2),
            item("album", "OCTANE (Deluxe)", ["Don Toliver"], 3), item("playlist", "OCTANE", ["Don Toliver"], 4),
            item("album", "Trio", ["A", "B", "C"], 5),
        ].joined(separator: ",")
        let page = Data(
            #"<script id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[\#(top)]},{"items":[\#(shelf)]}]}}]}</script>"#
                .utf8)
        func pages(_ title: String, _ artist: String) -> [String] {
            ArtistProfileClient.applePages(inSearch: page, album: title, artist: artist).map(\.lastPathComponent)
        }
        XCTAssertEqual(pages("Octane", "Don Toliver"), ["1", "3"])
        XCTAssertEqual(pages("Trio", "A, B & C"), ["5"])
        XCTAssertEqual(pages("Trio", "A"), ["5"])
        XCTAssertEqual(pages("Trio", "A feat. D"), ["5"])
        XCTAssertEqual(pages("Trio", "B"), [])
        XCTAssertEqual(pages("Trio (Deluxe)", "A"), [])
        XCTAssertEqual(ArtistProfileClient.applePages(inSearch: Data(), album: "Trio", artist: "A"), [])
    }

    func testPicksTheSmallestSharpSize() {
        func size(_ streams: [(Int, Int)]) -> String? {
            let text = streams.map {
                "#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=\($0.1),RESOLUTION=\($0.0)x\($0.0)\n\($0.0)_\($0.1).m3u8"
            }
            return AlbumMotion.size(in: "#EXTM3U\n" + text.joined(separator: "\n"), from: list)?.lastPathComponent
        }
        XCTAssertEqual(size([(486, 100), (1080, 4000), (1078, 3000), (2160, 7000)]), "1078_3000.m3u8")
        XCTAssertEqual(size([(360, 100), (486, 900), (486, 600)]), "486_600.m3u8")
        XCTAssertNil(size([]))
    }

    func testOnlyUnprotectedSingleFilesAreUsed() {
        let parts = "#EXTM3U\n#EXT-X-MAP:URI=\"a.mp4\",BYTERANGE=\"9@0\"\n#EXT-X-BYTERANGE:5@9\na.mp4\n"
        XCTAssertEqual(
            AlbumMotion.file(in: parts + "#EXT-X-BYTERANGE:5@14\na.mp4", from: list)?.absoluteString,
            "https://mvod.itunes.apple.com/itunes-assets/v4/a.mp4")
        XCTAssertNil(AlbumMotion.file(in: parts + "b.mp4", from: list))
        XCTAssertNil(AlbumMotion.file(in: "#EXT-X-KEY:METHOD=SAMPLE-AES\n" + parts, from: list))
    }

    func testAlbumsMatchByArtistAndTitle() throws {
        func album(_ artist: String, _ title: String, _ id: Int) -> String {
            #"{"artistName":"\#(artist)","collectionName":"\#(title)","collectionViewUrl":"https://music.apple.com/\#(id)"}"#
        }
        let results = Data(
            #"""
            {"results":[\#(album("Taylor Swift", "Midnights (The Til Dawn Edition)", 1)),
            \#(album("Taylor Swift", "Midnights", 2)),\#(album("Someone", "Midnights", 3)),
            \#(album("Taylor Swift", "Midnights Live", 4))]}
            """#.utf8)
        func pages(_ title: String) throws -> [String] {
            try ArtistProfileClient.applePages(results, album: title, artist: "taylor swift").map(\.lastPathComponent)
        }
        XCTAssertEqual(try pages("Midnights"), ["2", "1"])
        XCTAssertEqual(try pages("Midnights [Deluxe]"), ["1", "2"])
        XCTAssertEqual(try pages("Lover"), [])
        XCTAssertEqual(AlbumMotion.plainTitle("ALL MY LOVE - Single"), "all my love")
        XCTAssertEqual(AlbumMotion.plainTitle("30"), "30")
    }
}
