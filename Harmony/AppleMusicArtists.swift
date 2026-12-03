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

    static func profile(named name: String) async throws -> ArtistProfile? {
        let key = ArtistProfileText.normalized(name)
        guard !key.isEmpty, key != "unknown artist" else { return nil }
        var request = MusicCatalogSearchRequest(term: name, types: [MusicKit.Artist.self])
        request.limit = 25
        let response = try await request.response()
        // Search ranks by relevance, so the first exact name is the best-known artist with it.
        guard let artist = response.artists.first(where: { ArtistProfileText.normalized($0.name) == key }) else {
            return nil
        }
        let credit = ArtistProfileCredit(name: "Apple Music")
        let notes = artist.editorialNotes
        let biography = ArtistProfileText.plain(notes?.standard) ?? ArtistProfileText.plain(notes?.short)
        let photo = artist.artwork?.url(width: 1200, height: 1200).flatMap { $0.scheme == "https" ? $0 : nil }
        let profile = ArtistProfile(
            name: artist.name, biography: biography, biographyCredit: biography == nil ? nil : credit,
            photoURL: photo, photoCredit: photo == nil ? nil : credit)
        return profile.hasContent ? profile : nil
    }
}
