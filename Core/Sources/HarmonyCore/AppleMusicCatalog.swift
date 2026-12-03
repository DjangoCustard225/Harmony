import Foundation

/// An artist as the Apple Music catalogue API describes it.
public struct AppleMusicArtistRecord: Sendable, Equatable {
    public let id: String
    public let name: String
    /// A photo URL with `{w}` and `{h}` placeholders for the size.
    public let artworkTemplate: String?
    public let biography: String?

    public init(id: String, name: String, artworkTemplate: String?, biography: String?) {
        self.id = id; self.name = name; self.artworkTemplate = artworkTemplate; self.biography = biography
    }

    public func photoURL(size: Int) -> URL? {
        guard let artworkTemplate else { return nil }
        let filled = artworkTemplate.replacingOccurrences(of: "{w}", with: String(size))
            .replacingOccurrences(of: "{h}", with: String(size)).replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: "jpg")
        guard let url = URL(string: filled), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    public var profile: ArtistProfile? {
        let credit = ArtistProfileCredit(name: "Apple Music")
        let photo = photoURL(size: 1200)
        let profile = ArtistProfile(
            name: name, biography: biography, biographyCredit: biography == nil ? nil : credit,
            photoURL: photo, photoCredit: photo == nil ? nil : credit)
        return profile.hasContent ? profile : nil
    }
}

/// Builds Apple Music catalogue requests and reads their responses.
public enum AppleMusicCatalog {
    public static func searchURL(storefront: String, term: String) -> URL? {
        var parts = URLComponents(string: "https://api.music.apple.com/v1/catalog/")
        parts?.path += storefront + "/search"
        parts?.queryItems = [
            URLQueryItem(name: "term", value: term), URLQueryItem(name: "types", value: "artists"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        // A literal "+" would be read as a space, as in "Florence + the Machine".
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url
    }

    /// An artist's catalogue page. `withBio` also asks for the About text Apple Music shows,
    /// which isn't sent unless requested.
    public static func artistURL(storefront: String, id: String, withBio: Bool = true) -> URL? {
        var parts = URLComponents(string: "https://api.music.apple.com/v1/catalog/")
        parts?.path += storefront + "/artists/" + id
        if withBio { parts?.queryItems = [URLQueryItem(name: "extend", value: "artistBio")] }
        return parts?.url
    }

    /// The first artist in a search response whose name matches `name`. Search ranks by
    /// relevance, so this is the best-known artist with that name.
    public static func bestArtist(inSearch data: Data, name: String) throws -> AppleMusicArtistRecord? {
        struct Response: Decodable {
            struct Results: Decodable { let artists: Page? }
            let results: Results?
        }
        let key = ArtistProfileText.normalized(name)
        return try JSONDecoder().decode(Response.self, from: data).results?.artists?.data?
            .compactMap(\.record).first { ArtistProfileText.normalized($0.name) == key }
    }

    /// The artist in a catalogue artist response.
    public static func artist(inResource data: Data) throws -> AppleMusicArtistRecord? {
        try JSONDecoder().decode(Page.self, from: data).data?.compactMap(\.record).first
    }

    private struct Page: Decodable { let data: [Resource]? }
    private struct Resource: Decodable {
        struct Attributes: Decodable {
            struct Artwork: Decodable { let url: String? }
            struct Notes: Decodable { let standard: String?; let short: String? }
            let name: String?
            let artwork: Artwork?
            let artistBio: String?
            let editorialNotes: Notes?
        }
        let id: String?
        let attributes: Attributes?
        var record: AppleMusicArtistRecord? {
            guard let id, !id.isEmpty, let name = attributes?.name else { return nil }
            let notes = attributes?.editorialNotes
            return AppleMusicArtistRecord(
                id: id, name: name, artworkTemplate: attributes?.artwork?.url,
                biography: ArtistProfileText.plain(attributes?.artistBio) ?? ArtistProfileText.plain(notes?.standard)
                    ?? ArtistProfileText.plain(notes?.short))
        }
    }
}
