import Foundation
import MusicKit
import HarmonyCore

/// Finds an artist's photo and bio in the Apple Music catalogue. Only the artist's name is sent;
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

    /// Reads the catalogue API's JSON directly, which always carries the photo as a web address
    /// and the editorial notes. MusicKit signs the requests.
    static func profile(named name: String) async throws -> ArtistProfile? {
        let key = ArtistProfileText.normalized(name)
        guard !key.isEmpty, key != "unknown artist" else { return nil }
        let storefront = try await MusicDataRequest.currentCountryCode
        guard let searchURL = AppleMusicCatalog.searchURL(storefront: storefront, term: name) else { return nil }
        let search = try await MusicDataRequest(urlRequest: URLRequest(url: searchURL)).response()
        guard let found = try AppleMusicCatalog.bestArtist(inSearch: search.data, name: name) else { return nil }
        guard found.biography == nil, let detailed = await detailedArtist(id: found.id, storefront: storefront)
        else { return found.profile }
        return AppleMusicArtistRecord(
            id: found.id, name: found.name, artworkTemplate: found.artworkTemplate ?? detailed.artworkTemplate,
            biography: detailed.biography
        ).profile
    }

    /// The artist's catalogue page with its bio. Bios are often only written in English, so
    /// the US catalogue is tried when the local one has none. Artist IDs are the same in every
    /// country. A failed request just means no bio.
    private static func detailedArtist(id: String, storefront: String) async -> AppleMusicArtistRecord? {
        var fallback: AppleMusicArtistRecord?
        for country in storefront == "us" ? ["us"] : [storefront, "us"] {
            // Ask for the About text, and if the catalogue rejects that, for the plain page.
            for withBio in [true, false] {
                guard let url = AppleMusicCatalog.artistURL(storefront: country, id: id, withBio: withBio),
                    let response = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                else { continue }
                let record = try? AppleMusicCatalog.artist(inResource: response.data)
                if record?.biography != nil { return record }
                fallback = fallback ?? record
                break
            }
        }
        return fallback
    }
}
