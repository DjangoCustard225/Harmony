import XCTest
@testable import HarmonyCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class ArtistProfileTests: XCTestCase {
    func testPlainTextStripsMarkupAndKeepsParagraphs() {
        XCTAssertEqual(
            ArtistProfileText.plain("<p>Producer &amp; songwriter.</p><script>bad()</script><p>Biography.</p>"),
            "Producer & songwriter.\n\nBiography.")
        XCTAssertNil(ArtistProfileText.plain("  <p></p> "))
        XCTAssertNil(ArtistProfileText.plain(nil))
    }
    func testBiographyEntitiesDecodeOnceIncludingNumericForms() {
        XCTAssertEqual(
            ArtistProfileText.plain("&lt;3 &amp;lt;b&amp;gt; &#233;&#x41; &#39;x&apos; &bogus; & end&amp;"),
            "<3 &lt;b&gt; éA 'x' &bogus; & end&")
    }
    func testNamesMatchIgnoringCaseAccentsAndSpaces() {
        XCTAssertEqual(ArtistProfileText.normalized(" Björk "), ArtistProfileText.normalized("bjork"))
        XCTAssertNotEqual(
            ArtistProfileText.normalized("Benny Blanco"), ArtistProfileText.normalized("Benny Blanco & Other"))
    }
    func testCachedProfilesKeepOnlyAppleMusicPhotos() throws {
        let apple = ArtistProfile(
            name: "Test", photoURL: URL(string: "https://is1-ssl.mzstatic.com/photo.jpg")!,
            photoCredit: ArtistProfileCredit(name: "Apple Music"))
        XCTAssertEqual(apple.supportedSourcesOnly?.photoURL, apple.photoURL)
        let old = ArtistProfile(
            name: "Test", photoURL: URL(string: "https://cdn-images.dzcdn.net/photo.jpg")!,
            photoCredit: ArtistProfileCredit(name: "Deezer"))
        XCTAssertNil(old.supportedSourcesOnly)
    }
    func testOldCachedProfilesWithBiographiesStillDecode() throws {
        let data = Data(
            #"{"name":"Test","biography":"Old","biographyCredit":{"name":"Deezer"},"photoURL":"https://is1-ssl.mzstatic.com/p.jpg","photoCredit":{"name":"Apple Music"}}"#
                .utf8)
        let profile = try JSONDecoder().decode(ArtistProfile.self, from: data)
        XCTAssertEqual(profile.photoURL?.host, "is1-ssl.mzstatic.com")
    }
}

final class AppleMusicCatalogTests: XCTestCase {
    func testSearchPicksTheFirstExactNameWithAPhoto() throws {
        let data = Data(
            #"{"results":{"artists":{"data":[{"id":"1","type":"artists","attributes":{"name":"The Weeknd Tribute"}},{"id":"479756766","type":"artists","attributes":{"name":"The Weeknd","artwork":{"url":"https://is1-ssl.mzstatic.com/image/thumb/a/{w}x{h}bb.jpg"}}},{"id":"2","type":"artists","attributes":{"name":"The Weeknd"}}]}}}"#
                .utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.bestArtist(inSearch: data, name: "the weeknd"))
        XCTAssertEqual(record.id, "479756766")
        let profile = try XCTUnwrap(record.profile)
        XCTAssertEqual(
            profile.photoURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/a/1200x1200bb.jpg")
        XCTAssertEqual(profile.photoCredit?.name, "Apple Music")
    }
    func testMissingPhotoAndNoMatch() throws {
        let data = Data(#"{"results":{"artists":{"data":[{"id":"9","attributes":{"name":"Solo"}}]}}}"#.utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.bestArtist(inSearch: data, name: "Solo"))
        XCTAssertNil(record.profile)
        XCTAssertNil(try AppleMusicCatalog.bestArtist(inSearch: data, name: "Other"))
        XCTAssertNil(try AppleMusicCatalog.bestArtist(inSearch: Data(#"{"results":{}}"#.utf8), name: "Solo"))
    }
    func testPhotoTemplatesWithCropAndFormat() throws {
        let data = Data(
            #"{"results":{"artists":{"data":[{"id":"5","attributes":{"name":"A","artwork":{"url":"https://x.mzstatic.com/{w}x{h}{c}.{f}"}}}]}}}"#
                .utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.bestArtist(inSearch: data, name: "A"))
        XCTAssertEqual(record.photoURL(size: 300)?.absoluteString, "https://x.mzstatic.com/300x300bb.jpg")
    }
    func testSearchURLEncodesTheTerm() throws {
        let search = try XCTUnwrap(AppleMusicCatalog.searchURL(storefront: "ae", term: "Florence + the Machine"))
        XCTAssertEqual(
            search.absoluteString,
            "https://api.music.apple.com/v1/catalog/ae/search?term=Florence%20%2B%20the%20Machine&types=artists&limit=25"
        )
    }
}

final class WikipediaTests: XCTestCase {
    func testSearchKeepsMusiciansAndBandsWithTheSameName() throws {
        let data = Data(
            #"{"search":[{"id":"Q1","label":"Nirvana","description":"concept in Buddhism"},{"id":"Q11649","label":"Nirvana","description":"American rock band"},{"id":"Q3","label":"Nirvana Tribute","description":"band"},{"id":"Q4","label":"Nirvana","description":"British psychedelic rock band"},{"id":"Q5","label":"Kurt","description":"singer","match":{"type":"alias","text":"nirvana"}}]}"#
                .utf8)
        XCTAssertEqual(try WikipediaClient.musicalItems(inSearch: data, name: "nirvana"), ["Q11649", "Q4", "Q5"])
    }
    func testMusicalDescriptions() {
        XCTAssertTrue(WikipediaClient.isMusical("Canadian singer-songwriter and record producer"))
        XCTAssertTrue(WikipediaClient.isMusical("American electronic music duo"))
        XCTAssertTrue(WikipediaClient.isMusical("South Korean girl group"))
        XCTAssertFalse(WikipediaClient.isMusical("Wikimedia disambiguation page"))
        XCTAssertFalse(WikipediaClient.isMusical("1991 film directed by someone"))
        XCTAssertFalse(WikipediaClient.isMusical("adjective"))
        XCTAssertFalse(WikipediaClient.isMusical("Japanese business group"))
        XCTAssertFalse(WikipediaClient.isMusical(nil))
    }
    func testFirstArticleFollowsSearchOrder() throws {
        let data = Data(
            #"{"entities":{"Q4":{"sitelinks":{"enwiki":{"title":"Nirvana (British band)"}}},"Q11649":{"sitelinks":{"enwiki":{"title":"Nirvana (band)"}}},"Q9":{"sitelinks":{}}}}"#
                .utf8)
        XCTAssertEqual(
            try WikipediaClient.firstArticle(inEntities: data, order: ["Q9", "Q11649", "Q4"]), "Nirvana (band)")
        XCTAssertNil(try WikipediaClient.firstArticle(inEntities: data, order: ["Q9"]))
    }
    func testExtractBecomesParagraphsWithALink() throws {
        let data = Data(
            #"{"query":{"pages":[{"title":"The Weeknd","extract":"Abel Tesfaye is a singer.\n\nHe began in 2010.\n","fullurl":"https://en.wikipedia.org/wiki/The_Weeknd"}]}}"#
                .utf8)
        let biography = try XCTUnwrap(WikipediaClient.biography(inExtract: data))
        XCTAssertEqual(biography.text, "Abel Tesfaye is a singer.\n\nHe began in 2010.")
        XCTAssertEqual(biography.articleURL?.absoluteString, "https://en.wikipedia.org/wiki/The_Weeknd")
        XCTAssertNil(try WikipediaClient.biography(inExtract: Data(#"{"query":{"pages":[{"missing":true}]}}"#.utf8)))
        XCTAssertNil(try WikipediaClient.biography(inExtract: Data(#"{"query":{"pages":[{"extract":" \n"}]}}"#.utf8)))
    }
    func testPronunciationLeftoversAreRemoved() {
        XCTAssertEqual(
            WikipediaClient.tidy(
                "Björk Guðmundsdóttir  (, BYURK, Icelandic: [pjœr̥k ˈkvʏð] ; born 21 November 1965) is"),
            "Björk Guðmundsdóttir (born 21 November 1965) is")
        XCTAssertEqual(WikipediaClient.tidy("Sade ( ) are a band"), "Sade are a band")
        XCTAssertEqual(
            WikipediaClient.tidy("Abel Tesfaye (born February 16, 1990), known as"),
            "Abel Tesfaye (born February 16, 1990), known as")
    }
    func testURLsEncodePlusSigns() throws {
        let url = try XCTUnwrap(WikipediaClient.searchURL(name: "Florence + the Machine"))
        XCTAssertTrue(url.absoluteString.contains("search=Florence%20%2B%20the%20Machine"))
        XCTAssertEqual(url.host, "www.wikidata.org")
        XCTAssertEqual(WikipediaClient.extractURL(title: "AC/DC")?.host, "en.wikipedia.org")
    }
    /// Calls the real services; run with HARMONY_LIVE_WIKIPEDIA=1.
    func testLiveBiographies() async throws {
        guard ProcessInfo.processInfo.environment["HARMONY_LIVE_WIKIPEDIA"] != nil else {
            throw XCTSkip("Set HARMONY_LIVE_WIKIPEDIA=1 to call Wikipedia")
        }
        let client = WikipediaClient()
        for name in ["The Weeknd", "Nirvana", "Dido", "Imagine Dragons", "Florence + the Machine", "AC/DC", "Björk"] {
            let biography = try await client.biography(for: name)
            print(
                "LIVE", name, "→", biography?.articleURL?.lastPathComponent ?? "none", "·",
                biography.map { String($0.text.prefix(90)) } ?? "")
            XCTAssertNotNil(biography, name)
        }
    }
    func testClientChainsTheThreeLookups() async throws {
        WikiProtocol.responses = [
            "wbsearchentities": #"{"search":[{"id":"Q2121062","label":"The Weeknd","description":"Canadian singer"}]}"#,
            "wbgetentities": #"{"entities":{"Q2121062":{"sitelinks":{"enwiki":{"title":"The Weeknd"}}}}}"#,
            "query":
                #"{"query":{"pages":[{"extract":"Abel Tesfaye is a singer.","fullurl":"https://en.wikipedia.org/wiki/The_Weeknd"}]}}"#,
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WikiProtocol.self]
        let client = WikipediaClient(session: URLSession(configuration: config))
        let biography = try await client.biography(for: "The Weeknd")
        XCTAssertEqual(biography?.text, "Abel Tesfaye is a singer.")
        let none = try await client.biography(for: "Unknown artist")
        XCTAssertNil(none)
    }
}

private final class WikiProtocol: URLProtocol {
    nonisolated(unsafe) static var responses: [String: String] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let action =
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "action" }?.value ?? ""
        let body = Self.responses[action].map { Data($0.utf8) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
