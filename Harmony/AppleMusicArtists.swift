import Foundation
import MusicKit
import HarmonyCore

/// Finds an artist's photo in the Apple Music catalogue. Only the artist's name is sent;
/// no subscription is needed, but the person must allow Harmony to use Apple Music.
enum AppleMusicArtists {
    /// Whether lookups are allowed, asking the first time. Returns false once the person declines.
    static func authorize() async -> Bool {
        switch MusicAuthorization.currentStatus {
        case .authorized: true
        case .notDetermined: await MusicAuthorization.request() == .authorized
        default: false
        }
    }

    /// Reads the catalogue API's JSON directly, which always carries the photo as a web address.
    /// MusicKit signs the request.
    static func profile(named name: String) async throws -> ArtistProfile? {
        let key = ArtistProfileText.normalized(name)
        guard !key.isEmpty, key != "unknown artist" else { return nil }
        let storefront = try await MusicDataRequest.currentCountryCode
        guard let url = AppleMusicCatalog.searchURL(storefront: storefront, term: name) else { return nil }
        let search = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        return try AppleMusicCatalog.bestArtist(inSearch: search.data, name: name)?.profile
    }
}
