import XCTest
@testable import HarmonyCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class ArtistProfileTests: XCTestCase {
    func testBiographyEntitiesDecodeOnceIncludingNumericForms() throws {
        let data = Data(
            #"{"data":{"artist":{"bio":{"full":"&lt;3 &amp;lt;b&amp;gt; &#233;&#x41; &#39;x&apos; &bogus; & end&amp;"}}}}"#
                .utf8)
        XCTAssertEqual(try ArtistProfileClient.deezerBiography(data), "<3 &lt;b&gt; éA 'x' &bogus; & end&")
    }
    func testDeezerMatchesNamesAndPrefersTheMostPopularNamesake() throws {
        let data = Data(
            #"{"data":[{"id":1,"name":"Benny Blanco","nb_fan":2},{"id":2,"name":"Benny Blanco","nb_fan":200},{"id":3,"name":"Benny Blanco & Other","nb_fan":1000}]}"#
                .utf8)
        XCTAssertEqual(try ArtistProfileClient.deezerArtist(data, name: "benny blanco")?.id, 2)
        XCTAssertNil(try ArtistProfileClient.deezerArtist(data, name: "Unrelated"))
        XCTAssertThrowsError(try ArtistProfileClient.deezerArtist(Data(#"{"error":{"code":4}}"#.utf8), name: "Test"))
    }
    func testDeezerBiographyAndErrors() throws {
        let data = Data(
            #"{"data":{"artist":{"bio":{"full":"<p>Producer &amp; songwriter.</p><p>Another paragraph.</p>"}}}}"#.utf8)
        XCTAssertEqual(try ArtistProfileClient.deezerBiography(data), "Producer & songwriter.\n\nAnother paragraph.")
        XCTAssertNil(try ArtistProfileClient.deezerBiography(Data(#"{"data":{"artist":{"bio":null}}}"#.utf8)))
        XCTAssertThrowsError(
            try ArtistProfileClient.deezerBiography(Data(#"{"errors":[{"message":"Unavailable"}]}"#.utf8)))
    }
    func testCachedProfilesKeepOnlyDeezerFields() throws {
        let old = ArtistProfile(
            name: "Test", biography: "Old biography",
            biographyCredit: ArtistProfileCredit(name: "TheAudioDB"),
            photoURL: URL(string: "https://cdn-images.dzcdn.net/photo.jpg")!,
            photoCredit: ArtistProfileCredit(name: "Deezer"))
        let retained = try XCTUnwrap(old.musicServiceSourcesOnly)
        XCTAssertNil(retained.biography)
        XCTAssertEqual(retained.photoURL, old.photoURL)
        let unsupported = ArtistProfile(name: "Test", biography: "Old", biographyCredit: old.biographyCredit)
        XCTAssertNil(unsupported.musicServiceSourcesOnly)
    }
    func testCompleteDeezerProfile() async throws {
        let client = mockClient(biography: "Biography", primaryPhoto: true)
        let profile = try await client.profile(name: "Test")
        XCTAssertEqual(profile?.biography, "Biography")
        XCTAssertEqual(profile?.photoCredit?.name, "Deezer")
        XCTAssertEqual(ProfileProtocol.requests.first?.url?.host, "api.deezer.com")
    }
    func testPartialProfilesAndFailures() async throws {
        var profile = try await mockClient(biography: nil, primaryPhoto: true).profile(name: "Test")
        XCTAssertNil(profile?.biography)
        XCTAssertEqual(profile?.photoURL?.host, "cdn-images.dzcdn.net")
        profile = try await mockClient(biography: "Biography", primaryPhoto: false).profile(name: "Test")
        XCTAssertEqual(profile?.biographyCredit?.name, "Deezer")
        XCTAssertNil(profile?.photoURL)
        profile = try await mockClient(biography: "Biography", primaryPhoto: true, placeholder: true)
            .profile(name: "Test")
        XCTAssertNil(profile?.photoURL)
        do {
            _ = try await mockClient(biography: nil, primaryPhoto: false, failPrimary: true).profile(name: "Test")
            XCTFail("Expected the lookup to fail")
        } catch {}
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
    func testApplePicturesComeFromThePageData() {
        let images = "https://is1-ssl.mzstatic.com/image/thumb/", photo = images + "AMCArtistImages221/v4/63/a.png"
        func pictures(_ top: String) -> ArtistProfileClient.ApplePictures {
            ArtistProfileClient.applePictures(
                inPage: Data(
                    #"""
                    <meta property="og:image" content="\#(photo)/1200x630cw.png"><script type="application/json" \#
                    id="serialized-server-data">{"data":[{"data":{"sections":[{"items":[{\#(top)}]}]}}]}</script>
                    """#.utf8))
        }
        let found = pictures(
            #"""
            "artistLogo":{"dictionary":{"bgColor":"7332b4","url":"\#(images)bvq/{w}x{h}{c}.{f}"},"cropStyle":"bb"},
            "artwork":{"dictionary":{"bgColor":"ffffff","url":"\#(images)Features/b.png/{w}x{h}{c}.{f}"}},
            "colorBackdropArtwork":{"dictionary":{"bgColor":"0090d5","url":"\#(photo)/{w}x{h}{c}.{f}"}}
            """#)
        XCTAssertEqual(found.photo?.absoluteString, photo + "/1200x1200cc.jpg")
        XCTAssertEqual(found.photoColor, "0090d5")
        XCTAssertEqual(found.logo?.absoluteString, images + "bvq/900x450bb.png")
        let bare = pictures(#""artistLogo":null,"artwork":{"dictionary":{"url":"https://example.com/{w}x{h}.png"}}"#)
        XCTAssertNotNil(bare.photo)
        XCTAssertNil(bare.photoColor)
        XCTAssertNil(bare.logo)
        XCTAssertNil(pictures(#""artistLogo":{"dictionary":{"url":"https://example.com/a/{w}x{h}{c}.{f}"}}"#).logo)
    }
    func testAppleSearchesStayUnderItsLimit() async throws {
        ProfileProtocol.configure { _ in (200, Data(#"{"results":[]}"#.utf8)) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        let client = ArtistProfileClient(session: URLSession(configuration: config))
        for index in 0..<15 {
            let pictures = try await client.applePictures(name: "Artist \(index)", waits: false)
            XCTAssertEqual(pictures, .init())
        }
        do {
            _ = try await client.applePictures(name: "One more", waits: false)
            XCTFail("Expected it to be too busy")
        } catch is ArtistProfileClient.Busy {}
        XCTAssertEqual(ProfileProtocol.requests.count, 15)
        XCTAssertEqual(ProfileProtocol.requests.first?.url?.host, "itunes.apple.com")
    }
    func testLiveDeezerFixtures() throws {
        let env = ProcessInfo.processInfo.environment
        guard let search = env["HARMONY_DEEZER_FIXTURE"], let biography = env["HARMONY_DEEZER_BIO_FIXTURE"] else {
            throw XCTSkip("Set saved Deezer search and biography fixtures")
        }
        let artist = try XCTUnwrap(
            ArtistProfileClient.deezerArtist(Data(contentsOf: URL(fileURLWithPath: search)), name: "benny blanco"))
        XCTAssertEqual(artist.id, 1547598)
        XCTAssertTrue(
            try XCTUnwrap(ArtistProfileClient.deezerBiography(Data(contentsOf: URL(fileURLWithPath: biography)))).count
                > 100)
    }

    private func mockClient(
        biography: String?, primaryPhoto: Bool, failPrimary: Bool = false, placeholder: Bool = false
    ) -> ArtistProfileClient {
        ProfileProtocol.configure { request in
            switch request.url?.host {
            case "api.deezer.com":
                if failPrimary { return (503, Data("{}".utf8)) }
                let photo =
                    placeholder
                    ? "https://cdn-images.dzcdn.net/images/artist//1000x1000.jpg"
                    : "https://cdn-images.dzcdn.net/artist.jpg"
                let record: [String: Any] = [
                    "id": 12, "name": "Test", "nb_fan": 100, "picture_xl": primaryPhoto ? photo : "",
                ]
                return (200, try! JSONSerialization.data(withJSONObject: ["data": [record]]))
            case "auth.deezer.com":
                let claims = try! JSONSerialization.data(withJSONObject: [
                    "exp": Date().addingTimeInterval(3600).timeIntervalSince1970
                ])
                let token =
                    "header." + claims.base64EncodedString().replacingOccurrences(of: "=", with: "") + ".signature"
                return (200, try! JSONSerialization.data(withJSONObject: ["jwt": token]))
            case "pipe.deezer.com":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
                return (
                    200,
                    try! JSONSerialization.data(withJSONObject: ["data": ["artist": ["bio": ["full": biography ?? ""]]]]
                    )
                )
            default:
                XCTFail("Unexpected provider host")
                return (500, Data("{}".utf8))
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        return ArtistProfileClient(session: URLSession(configuration: config))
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
