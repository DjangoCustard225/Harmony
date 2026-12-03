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
