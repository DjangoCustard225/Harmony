import XCTest
@testable import HarmonyCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class ArtistProfileTests: XCTestCase {
    /// An artist's page with these fields at the top, and maybe more sections.
    private func page(_ top: String, more: String = "") -> Data {
        Data(
            #"""
            <script type="application/json" id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[{\#
            \#(top)}]}\#(more)]}}]}</script>
            """#.utf8)
    }
    func testBiographyEntitiesDecodeOnceIncludingNumericForms() throws {
        func biography(_ text: String) throws -> String? {
            try ArtistProfileClient.profile(name: "Test", inPage: page(#""bio":"\#(text)""#)).biography
        }
        XCTAssertEqual(
            try biography("&lt;3 &amp;lt;b&amp;gt; &#233;&#x41; &#39;x&apos; &bogus; & end&amp;"),
            "<3 &lt;b&gt; éA 'x' &bogus; & end&")
        XCTAssertEqual(
            try biography(#"Their <i>debut</I> &amp; more.\n\r\n∙ One\r\n∙ Two  "#),
            "Their debut & more.\n\n∙ One\n∙ Two")
        XCTAssertNil(try biography(" "))
    }
    func testChartsComeFromThePage() throws {
        let found = try ArtistProfileClient.profile(
            name: "Test",
            inPage: page(
                #""bio":null"#,
                more: #"""
                    ,{"id":"artists_1.marker.shelfgroup.FeaturedContent.TopSongs-Tracks","items":[{"title":"Latest",\#
                    "tracks":[{"title":"One"},{"title":"Two"}]}]},\#
                    {"id":"artists_1.marker.Albums-Square","items":[{"title":"Album"}]},\#
                    {"id":"artists_1.marker.SimilarArtists-Circle","items":[{"title":"Friend"}]}
                    """#))
        XCTAssertNil(found.biography)
        XCTAssertEqual(found.charts?.songs, ["One", "Two"])
        XCTAssertEqual(found.charts?.similar, ["Friend"])
        XCTAssertNil(try ArtistProfileClient.profile(name: "Test", inPage: page(#""bio":"Text""#)).charts)
    }
    func testPagesThatCannotBeReadAreFailures() {
        XCTAssertThrowsError(try ArtistProfileClient.profile(name: "Test", inPage: Data("<html></html>".utf8)))
    }
    func testProfilesFromEarlierVersionsKeepOnlyApplePictures() throws {
        func saved(photo: String, logo: String) throws -> ArtistProfile? {
            try JSONDecoder().decode(
                ArtistProfile.self,
                from: Data(
                    #"""
                    {"name":"Test","biography":"Old","biographyCredit":{"name":"Other"},"photoColor":"ffffff",\#
                    "photoURL":"\#(photo)"\#(logo)}
                    """#.utf8)
            ).applePicturesOnly
        }
        let apple = "https://is1-ssl.mzstatic.com/a.jpg", logo = #","logoURL":"https://is1-ssl.mzstatic.com/b.png""#
        let kept = try XCTUnwrap(saved(photo: apple, logo: ""))
        XCTAssertEqual(kept.photoURL?.absoluteString, apple)
        XCTAssertEqual(kept.photoColor, "ffffff")
        XCTAssertNil(kept.biography)
        let lettering = try XCTUnwrap(saved(photo: "https://example.com/a.jpg", logo: logo))
        XCTAssertNil(lettering.photoURL)
        XCTAssertNil(lettering.photoColor)
        XCTAssertNotNil(lettering.logoURL)
        XCTAssertNil(try saved(photo: "https://example.com/a.jpg", logo: ""))
    }
    func testApplePicksTheFirstArtistWithTheExactName() throws {
        func page(_ name: String) throws -> URL? {
            try ArtistProfileClient.applePage(
                Data(
                    #"{"results":[{"artistName":"Kristian Bush","artistLinkUrl":"https://music.apple.com/us/artist/3"},{"artistName":"Beyoncé","artistLinkUrl":"https://music.apple.com/us/artist/beyonc%C3%A9/1?uo=4"},{"artistName":"Beyoncé","artistLinkUrl":"https://music.apple.com/us/artist/2"},{"artistName":"Odd","artistLinkUrl":"https://example.com/4"},{"artistName":"None"}]}"#
                        .utf8), name: name)
        }
        XCTAssertEqual(try page("beyonce")?.absoluteString, "https://music.apple.com/us/artist/beyonc%C3%A9/1?uo=4")
        for name in ["Bush", "Odd", "None"] { XCTAssertNil(try page(name), name) }
    }
    func testApplePhotosLeaveOutCoversAndLogos() {
        func photo(_ url: String) -> String? {
            ArtistProfileClient.applePhoto(
                inPage: Data(
                    #"<head><meta name="x" content="y"><meta property="og:image" content="\#(url)"></head>"#.utf8)
            )?.absoluteString
        }
        let images = "https://is1-ssl.mzstatic.com/image/thumb/"
        XCTAssertEqual(
            photo(images + "AMCArtistImages211/v4/a8/file_cropped.png/1200x630cw.png"),
            images + "AMCArtistImages211/v4/a8/file_cropped.png/1200x1200cc.jpg")
        XCTAssertNotNil(photo(images + "Features221/v4/9c/mza_51.jpeg/1200x630cw.png"))
        for other in [
            images + "Music221/v4/0f/453897.jpg/1200x630cw.png", "https://music.apple.com/assets/meta/apple-music.png",
            "https://example.com/AMCArtistImages211/a.png/1200x630cw.png", "",
        ] { XCTAssertNil(photo(other), other) }
    }
    func testApplePicturesComeFromThePageData() throws {
        let images = "https://is1-ssl.mzstatic.com/image/thumb/", photo = images + "AMCArtistImages221/v4/63/a.png"
        func pictures(_ top: String) throws -> ArtistProfile {
            let tag = #"<meta property="og:image" content="\#(photo)/1200x630cw.png">"#
            return try ArtistProfileClient.profile(name: "Test", inPage: Data(tag.utf8) + page(top))
        }
        let found = try pictures(
            #"""
            "artistLogo":{"dictionary":{"bgColor":"7332b4","url":"\#(images)bvq/{w}x{h}{c}.{f}"},"cropStyle":"bb"},
            "artwork":{"dictionary":{"bgColor":"ffffff","url":"\#(images)Features/b.png/{w}x{h}{c}.{f}"}},
            "colorBackdropArtwork":{"dictionary":{"bgColor":"0090d5","url":"\#(photo)/{w}x{h}{c}.{f}"}}
            """#)
        XCTAssertEqual(found.photoURL?.absoluteString, photo + "/1200x1200cc.jpg")
        XCTAssertEqual(found.photoColor, "0090d5")
        XCTAssertEqual(found.logoURL?.absoluteString, images + "bvq/900x450bb.png")
        let bare = try pictures(
            #""artistLogo":null,"artwork":{"dictionary":{"url":"https://example.com/{w}x{h}.png"}}"#)
        XCTAssertNotNil(bare.photoURL)
        XCTAssertNil(bare.photoColor)
        XCTAssertNil(bare.logoURL)
        XCTAssertNil(
            try pictures(#""artistLogo":{"dictionary":{"url":"https://example.com/a/{w}x{h}{c}.{f}"}}"#).logoURL)
    }
    func testArtistsAreFoundOnTheSearchPageOnceAppleSearchesRunOut() async throws {
        let address = "https://music.apple.com/us/artist/test/1"
        let search = page(
            #"""
            "title":"Someone Else","contentDescriptor":{"kind":"artist","url":"https://music.apple.com/2"}},
            {"title":"Test","contentDescriptor":{"kind":"album","url":"https://music.apple.com/3"}},
            {"title":"TEST","contentDescriptor":{"kind":"artist","url":"\#(address)"}
            """#)
        let artist = page(#""bio":"Biography""#)
        ProfileProtocol.configure { request in
            switch request.url?.path {
            case "/search": (200, Data(#"{"results":[]}"#.utf8))
            case "/us/search": (200, search)
            case "/us/artist/test/1": (200, artist)
            default: (500, Data())
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        let client = ArtistProfileClient(session: URLSession(configuration: config))
        for _ in 0..<15 {
            let profile = try await client.profile(name: "Test")
            XCTAssertNil(profile)
        }
        XCTAssertEqual(Set(ProfileProtocol.requests.map { $0.url?.host }), ["itunes.apple.com"])
        let profile = try await client.profile(name: "Test")
        XCTAssertEqual(profile?.biography, "Biography")
        XCTAssertEqual(
            ProfileProtocol.requests.dropFirst(15).map { $0.url?.path }, ["/us/search", "/us/artist/test/1"])
        let missing = try await client.profile(name: "Nobody")
        XCTAssertNil(missing)
    }
    func testKnownPagesAreNotSearchedForAgain() async throws {
        let address = "https://music.apple.com/us/artist/test/1"
        let artist = page(#""bio":"Biography""#)
        let results = #"{"results":[{"artistName":"Test","artistLinkUrl":"\#(address)"}]}"#
        ProfileProtocol.configure { request in
            switch request.url?.path {
            case "/search": (200, Data(results.utf8))
            case "/us/artist/test/1": (200, artist)
            default: (404, Data())
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        let client = ArtistProfileClient(session: URLSession(configuration: config))
        let found = try await client.profile(name: "Test")
        XCTAssertEqual(found?.page?.absoluteString, address)
        let again = try await client.profile(name: "Test", known: found?.page)
        XCTAssertEqual(again?.biography, "Biography")
        XCTAssertEqual(
            ProfileProtocol.requests.map { $0.url?.path }, ["/search", "/us/artist/test/1", "/us/artist/test/1"])
        // A page that's gone leads to a new search.
        let moved = try await client.profile(name: "Test", known: URL(string: "https://music.apple.com/us/artist/9"))
        XCTAssertEqual(moved?.page?.absoluteString, address)
        XCTAssertEqual(
            ProfileProtocol.requests.dropFirst(3).map { $0.url?.path },
            ["/us/artist/9", "/search", "/us/artist/test/1"])
    }
    func testEitherSearchStandsInForTheOther() async throws {
        let address = "https://music.apple.com/us/artist/test/1"
        let search = page(#""title":"Test","contentDescriptor":{"kind":"artist","url":"\#(address)"}"#)
        let artist = page(#""bio":"Biography""#)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        // The quick search is down, gone, or answers with something else.
        for (status, answer) in [(500, ""), (404, ""), (200, "<html></html>")] {
            ProfileProtocol.configure { request in
                switch request.url?.path {
                case "/search": (status, Data(answer.utf8))
                case "/us/search": (200, search)
                case "/us/artist/test/1": (200, artist)
                default: (500, Data())
                }
            }
            let client = ArtistProfileClient(session: URLSession(configuration: config))
            let profile = try await client.profile(name: "Test")
            XCTAssertEqual(profile?.biography, "Biography", "\(status)")
        }
        // A search page that can't be read says nothing about the artist.
        ProfileProtocol.configure { _ in (200, Data("<html></html>".utf8)) }
        let client = ArtistProfileClient(session: URLSession(configuration: config))
        do {
            _ = try await client.profile(name: "Test")
            XCTFail("Expected a failure")
        } catch {}
    }
    func testWhatWasKnownStaysWhenAPageCannotBeRead() async throws {
        var known = ArtistProfile(name: "Test")
        known.biography = "Biography"
        known.photoURL = URL(string: "https://is1-ssl.mzstatic.com/a/1200x1200cc.jpg")
        known.photoColor = "112233"
        var found = ArtistProfile(name: "Test")
        XCTAssertEqual(found.filled(from: known), known)
        found.photoURL = URL(string: "https://is1-ssl.mzstatic.com/b/1200x1200cc.jpg")
        let filled = found.filled(from: known)
        XCTAssertEqual(filled.biography, "Biography")
        XCTAssertEqual(filled.photoURL, found.photoURL)
        XCTAssertNil(filled.photoColor, "The colour belongs to the other photo")
        XCTAssertEqual(found.filled(from: nil), found)

        var album = AlbumPage()
        album.notes = "About it"
        album.copyright = "℗ 2021"
        ProfileProtocol.configure { _ in (200, Data("<html></html>".utf8)) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        let client = ArtistProfileClient(session: URLSession(configuration: config))
        let page = try await client.album("Album", artist: "Test", known: album)
        XCTAssertEqual(page, album)
    }
    func testSavedApplePages() throws {
        guard let folder = ProcessInfo.processInfo.environment["HARMONY_APPLE_PAGES"] else {
            throw XCTSkip("Set a folder of saved artist pages")
        }
        for file in try FileManager.default.contentsOfDirectory(atPath: folder) where file.hasSuffix(".html") {
            let data = try Data(contentsOf: URL(fileURLWithPath: folder + "/" + file))
            let profile = try ArtistProfileClient.profile(name: file, inPage: data)
            XCTAssertGreaterThan(profile.biography?.count ?? 0, 100, file)
            XCTAssertFalse(profile.biography?.contains("<") ?? true, file)
            XCTAssertNotNil(profile.photoURL, file)
            XCTAssertGreaterThan(profile.charts?.songs.count ?? 0, 10, file)
            XCTAssertGreaterThan(profile.charts?.similar.count ?? 0, 5, file)
        }
    }
    func testUnknownArtistDoesNotContactProviders() async throws {
        let client = ArtistProfileClient()
        let profile = try await client.profile(name: "Unknown artist")
        XCTAssertNil(profile)
    }
}

private final class ProfileProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (Int, Data))?
    private static var recorded: [URLRequest] = []
    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }
    static func configure(_ handler: @escaping (URLRequest) -> (Int, Data)) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        recorded = []
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        let (status, data) = handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
