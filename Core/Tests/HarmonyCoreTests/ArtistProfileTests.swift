import XCTest
@testable import HarmonyCore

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
    func testCachedProfilesKeepOnlyAppleMusicFields() throws {
        let old = ArtistProfile(
            name: "Test", biography: "Old biography", biographyCredit: ArtistProfileCredit(name: "Deezer"),
            photoURL: URL(string: "https://is1-ssl.mzstatic.com/photo.jpg")!,
            photoCredit: ArtistProfileCredit(name: "Apple Music"))
        let retained = try XCTUnwrap(old.musicServiceSourcesOnly)
        XCTAssertNil(retained.biography)
        XCTAssertEqual(retained.photoURL, old.photoURL)
        let unsupported = ArtistProfile(name: "Test", biography: "Old", biographyCredit: old.biographyCredit)
        XCTAssertNil(unsupported.musicServiceSourcesOnly)
    }
    func testProfilesSurviveEncoding() throws {
        let credit = ArtistProfileCredit(name: "Apple Music")
        let profile = ArtistProfile(
            name: "Test", biography: "Bio", biographyCredit: credit,
            photoURL: URL(string: "https://is1-ssl.mzstatic.com/photo.jpg")!, photoCredit: credit)
        let restored = try JSONDecoder().decode(ArtistProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(restored.biography, profile.biography)
        XCTAssertEqual(restored.photoURL, profile.photoURL)
        XCTAssertEqual(restored.photoCredit?.name, "Apple Music")
    }
}

final class AppleMusicCatalogTests: XCTestCase {
    func testSearchPicksTheFirstExactNameWithPhotoAndNotes() throws {
        let data = Data(
            #"{"results":{"artists":{"data":[{"id":"1","type":"artists","attributes":{"name":"The Weeknd Tribute"}},{"id":"479756766","type":"artists","attributes":{"name":"The Weeknd","artwork":{"url":"https://is1-ssl.mzstatic.com/image/thumb/a/{w}x{h}bb.jpg"},"editorialNotes":{"standard":"<p>Abel Tesfaye &amp; co.</p>","short":"Short."}}},{"id":"2","type":"artists","attributes":{"name":"The Weeknd"}}]}}}"#
                .utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.bestArtist(inSearch: data, name: "the weeknd"))
        XCTAssertEqual(record.id, "479756766")
        XCTAssertEqual(record.biography, "Abel Tesfaye & co.")
        let profile = try XCTUnwrap(record.profile)
        XCTAssertEqual(
            profile.photoURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/a/1200x1200bb.jpg")
        XCTAssertEqual(profile.photoCredit?.name, "Apple Music")
        XCTAssertEqual(profile.biographyCredit?.name, "Apple Music")
    }
    func testMissingFieldsAndNoMatch() throws {
        let data = Data(#"{"results":{"artists":{"data":[{"id":"9","attributes":{"name":"Solo"}}]}}}"#.utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.bestArtist(inSearch: data, name: "Solo"))
        XCTAssertNil(record.profile)
        XCTAssertNil(try AppleMusicCatalog.bestArtist(inSearch: data, name: "Other"))
        XCTAssertNil(try AppleMusicCatalog.bestArtist(inSearch: Data(#"{"results":{}}"#.utf8), name: "Solo"))
    }
    func testArtistBioIsPreferredOverEditorialNotes() throws {
        let data = Data(
            #"{"data":[{"id":"5","attributes":{"name":"A","artistBio":"<b>Full</b> bio.","editorialNotes":{"standard":"Notes."}}}]}"#
                .utf8)
        XCTAssertEqual(try AppleMusicCatalog.artist(inResource: data)?.biography, "Full bio.")
    }
    func testArtistResourceUsesShortNotesWhenThatIsAllThereIs() throws {
        let data = Data(
            #"{"data":[{"id":"5","attributes":{"name":"A","artwork":{"url":"https://x.mzstatic.com/{w}x{h}{c}.{f}"},"editorialNotes":{"short":"One line."}}}]}"#
                .utf8)
        let record = try XCTUnwrap(AppleMusicCatalog.artist(inResource: data))
        XCTAssertEqual(record.biography, "One line.")
        XCTAssertEqual(record.photoURL(size: 300)?.absoluteString, "https://x.mzstatic.com/300x300bb.jpg")
    }
    func testURLsEncodeTheTermAndStorefront() throws {
        let search = try XCTUnwrap(AppleMusicCatalog.searchURL(storefront: "ae", term: "Florence + the Machine"))
        XCTAssertEqual(
            search.absoluteString,
            "https://api.music.apple.com/v1/catalog/ae/search?term=Florence%20%2B%20the%20Machine&types=artists&limit=25"
        )
        XCTAssertEqual(
            AppleMusicCatalog.artistURL(storefront: "us", id: "42")?.absoluteString,
            "https://api.music.apple.com/v1/catalog/us/artists/42?extend=artistBio")
        XCTAssertEqual(
            AppleMusicCatalog.artistURL(storefront: "us", id: "42", withBio: false)?.absoluteString,
            "https://api.music.apple.com/v1/catalog/us/artists/42")
    }
}
