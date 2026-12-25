import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The service a biography or photo came from.
public struct ArtistProfileCredit: Codable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
    public static let apple = ArtistProfileCredit(name: "Apple Music")
}

public struct ArtistProfile: Codable, Sendable {
    public var name: String
    public var biography: String?
    public var biographyCredit: ArtistProfileCredit?
    public var photoURL: URL?
    public var photoCredit: ArtistProfileCredit?
    /// The artist's name in their own lettering, as a transparent picture from Apple Music.
    public var logoURL: URL?
    /// Apple Music's background colour for the photo, as six hexadecimal digits.
    public var photoColor: String?
    /// Set when the biography couldn't be fetched, so it's worth asking again soon.
    public var isPartial: Bool?
    public init(
        name: String, biography: String? = nil, biographyCredit: ArtistProfileCredit? = nil,
        photoURL: URL? = nil, photoCredit: ArtistProfileCredit? = nil
    ) {
        self.name = name; self.biography = biography; self.biographyCredit = biographyCredit
        self.photoURL = photoURL; self.photoCredit = photoCredit
    }
    /// Remove fields from providers that Harmony no longer uses when reading older caches.
    public var musicServiceSourcesOnly: ArtistProfile? {
        var result = self
        if biographyCredit?.name != "Deezer" { result.biography = nil; result.biographyCredit = nil }
        if !["Deezer", ArtistProfileCredit.apple.name].contains(photoCredit?.name) {
            result.photoURL = nil
            result.photoCredit = nil
            result.photoColor = nil
        }
        return result.hasContent ? result : nil
    }
    public var hasContent: Bool { biography != nil || photoURL != nil }
}

/// Artist photos and moving covers from Apple Music's public pages, and biographies, rankings and other photos from Deezer.
public actor ArtistProfileClient {
    private let session: URLSession
    private var nextDeezerRequest = Date.distantPast
    private var anonymousToken: String?
    private var tokenExpiration = Date.distantPast
    /// When Apple was last searched, to stay under the 20 searches a minute it allows.
    private var appleSearches: [Date] = []
    private var clipFiles: [URL: URL] = [:]
    private static let appleSearchesPerMinute = 15
    public init(session: URLSession = .shared) { self.session = session }

    public func profile(name: String) async throws -> ArtistProfile? {
        guard !Self.normalized(name).isEmpty, Self.normalized(name) != "unknown artist" else { return nil }
        var profile: ArtistProfile?
        var lookupError: Error?
        do {
            if let artist = try await search(name) {
                profile = artist.profile
                do {
                    let token = try await deezerToken()
                    let body: [String: Any] = [
                        "operationName": "ArtistBio", "variables": ["artistId": String(artist.id)],
                        "query": "query ArtistBio($artistId: String!) { artist(artistId: $artistId) { bio { full } } }",
                    ]
                    let data = try await request(
                        URL(string: "https://pipe.deezer.com/api")!,
                        body: JSONSerialization.data(withJSONObject: body), token: token)
                    if let biography = try Self.deezerBiography(data) {
                        profile?.biography = biography
                        profile?.biographyCredit = artist.credit
                    }
                } catch {
                    try Task.checkCancellation()
                    lookupError = error
                    profile?.isPartial = true
                }
            }
        } catch {
            try Task.checkCancellation()
            lookupError = error
        }
        if profile?.hasContent == true { return profile }
        if let lookupError { throw lookupError }
        return nil
    }

    /// The artist's most played songs and the artists most like them, or nil when Deezer doesn't know the name.
    public func charts(name: String) async throws -> ArtistCharts? {
        guard !Self.normalized(name).isEmpty, Self.normalized(name) != "unknown artist" else { return nil }
        guard let artist = try await search(name) else { return nil }
        async let top = request(URL(string: "https://api.deezer.com/artist/\(artist.id)/top?limit=50")!)
        async let related = request(URL(string: "https://api.deezer.com/artist/\(artist.id)/related?limit=50")!)
        return try await ArtistCharts(songs: Self.deezerNames(top), similar: Self.deezerNames(related))
    }

    /// Too many artists were just looked up on Apple Music to ask about another one yet.
    public struct Busy: Error {}

    /// What Apple Music's page for an artist shows at the top.
    public struct ApplePictures: Equatable, Sendable {
        public var photo: URL?
        public var photoColor: String?
        public var logo: URL?
        public init(photo: URL? = nil, photoColor: String? = nil, logo: URL? = nil) {
            self.photo = photo
            self.photoColor = photoColor
            self.logo = logo
        }
    }

    /// The artist's pictures on Apple Music. Throws `Busy` when there have been too many searches lately,
    /// unless it `waits` for its turn.
    public func applePictures(name: String, waits: Bool) async throws -> ApplePictures {
        guard !Self.normalized(name).isEmpty, Self.normalized(name) != "unknown artist" else { return .init() }
        let results = try await searchApple("musicArtist", for: name, waits: waits)
        guard let page = try Self.applePage(results, name: name) else { return .init() }
        return Self.applePictures(inPage: try await request(page))
    }

    /// The moving versions of an album's cover, or nil without any. Waits its turn after other searches.
    public func motion(album: String, artist: String) async throws -> AlbumMotion? {
        guard !Self.normalized(album).isEmpty, !Self.normalized(artist).isEmpty else { return nil }
        let term = "\(artist) \(album)"
        let results = try await searchApple("album", for: term, waits: true)
        let pages = try Self.applePages(results, album: album, artist: artist).prefix(2)
        if let motion = try await motion(onOneOf: pages) { return motion }
        // That search leaves out some albums, and the explicit edition of many others, which is often the only
        // one with a moving cover. Apple Music's own search has them.
        var search = URLComponents(string: "https://music.apple.com/us/search")!
        search.queryItems = [URLQueryItem(name: "term", value: term)]
        let others = Self.applePages(inSearch: try await request(search.url!), album: album, artist: artist)
        let tried = Set(pages.map(\.lastPathComponent))
        return try await motion(onOneOf: others.filter { !tried.contains($0.lastPathComponent) }.prefix(2))
    }

    /// Reads the pages at the same time, since each takes over a second. The first one's cover goes first.
    private func motion(onOneOf pages: ArraySlice<URL>) async throws -> AlbumMotion? {
        guard let page = pages.first else { return nil }
        async let other = pages.count > 1 ? request(pages[pages.startIndex + 1]) : nil
        if let motion = AlbumMotion.inPage(try await request(page)) { return motion }
        return try await other.flatMap(AlbumMotion.inPage)
    }

    /// Where to download a clip from, as one file.
    public func file(of clip: AlbumMotion.Clip) async throws -> URL? {
        if let file = clipFiles[clip.sizes] { return file }
        let sizes = String(decoding: try await request(clip.sizes), as: UTF8.self)
        guard let size = AlbumMotion.size(in: sizes, from: clip.sizes) else { return nil }
        let file = AlbumMotion.file(in: String(decoding: try await request(size), as: UTF8.self), from: size)
        clipFiles[clip.sizes] = file
        return file
    }

    private func searchApple(_ entity: String, for term: String, waits: Bool) async throws -> Data {
        while true {
            appleSearches.removeAll { $0.timeIntervalSinceNow < -60 }
            guard appleSearches.count >= Self.appleSearchesPerMinute, let first = appleSearches.first else { break }
            guard waits else { throw Busy() }
            try await Task.sleep(for: .seconds(max(0.1, first.timeIntervalSinceNow + 60)))
        }
        appleSearches.append(Date())
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name: "term", value: term), URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "10"),
        ]
        return try await request(parts.url!)
    }

    /// The page of the best match with the artist's exact name; Apple lists the best known first.
    static func applePage(_ data: Data, name: String) throws -> URL? {
        struct Response: Decodable { let results: [Item] }
        struct Item: Decodable { let artistName: String?; let artistLinkUrl: String? }
        let match = try JSONDecoder().decode(Response.self, from: data).results.first {
            normalized($0.artistName ?? "") == normalized(name)
        }
        guard let page = https(match?.artistLinkUrl), page.host == "music.apple.com" else { return nil }
        return page
    }

    /// An album as Apple lists it.
    struct AppleAlbum: Equatable {
        let artist, title: String
        let page: URL
    }

    /// The pages of an album in the results of a search.
    static func applePages(_ data: Data, album: String, artist: String) throws -> [URL] {
        struct Response: Decodable { let results: [Item] }
        struct Item: Decodable {
            let artistName: String?
            let collectionName: String?
            let collectionViewUrl: String?
        }
        let found = try JSONDecoder().decode(Response.self, from: data).results.compactMap { item in
            https(item.collectionViewUrl).map {
                AppleAlbum(artist: item.artistName ?? "", title: item.collectionName ?? "", page: $0)
            }
        }
        return editions(of: album, by: artist, in: found)
    }

    /// The pages of an album on Apple Music's search page.
    static func applePages(inSearch data: Data, album: String, artist: String) -> [URL] {
        editions(of: album, by: artist, in: ApplePage.albums(in: data))
    }

    /// First the albums with this exact title, then its other editions.
    private static func editions(of album: String, by artist: String, in found: [AppleAlbum]) -> [URL] {
        let title = normalized(album), plain = AlbumMotion.plainTitle(album)
        let found = found.filter {
            $0.page.host == "music.apple.com" && normalized($0.artist) == normalized(artist)
        }
        let exact = found.filter { normalized($0.title) == title }
        let others = found.filter { normalized($0.title) != title && AlbumMotion.plainTitle($0.title) == plain }
        return (exact + others).map(\.page)
    }

    static func applePictures(inPage data: Data) -> ApplePictures {
        let top = ApplePage.top(of: data)
        var pictures = ApplePictures(photo: applePhoto(inPage: data))
        pictures.logo = ApplePage.picture(ApplePage.dictionary(top?["artistLogo"]), as: "900x450bb.png")
        // The page describes several pictures of the artist, among them this one.
        if let photo = pictures.photo?.deletingLastPathComponent().path {
            let match = top?.values.lazy.compactMap(ApplePage.dictionary).first {
                ApplePage.address($0).flatMap { URL(string: $0)?.path } == photo
            }
            pictures.photoColor = match?["bgColor"] as? String
        }
        return pictures
    }

    /// The photo a page offers for link previews. Artists without one get an album cover or Apple Music's
    /// logo there, which are left out.
    static func applePhoto(inPage data: Data) -> URL? {
        let head = String(decoding: data.prefix(100_000), as: UTF8.self)
        guard
            let tag = head.range(
                of: #"<meta[^>]*property="og:image"[^>]*content="[^"]+""#, options: .regularExpression),
            let content = head[tag].range(of: "content=\""),
            let url = https(decodeEntities(String(head[content.upperBound..<tag.upperBound].dropLast()))),
            url.host?.hasSuffix(".mzstatic.com") == true,
            url.path.contains("/AMCArtistImages") || url.path.contains("/Features")
        else { return nil }
        // The last part of the address is the size and crop to send.
        return url.deletingLastPathComponent().appendingPathComponent("1200x1200cc.jpg")
    }

    private func search(_ name: String) async throws -> DeezerArtist? {
        let scheduled = max(Date(), nextDeezerRequest)
        nextDeezerRequest = scheduled.addingTimeInterval(0.25)
        if scheduled > Date() { try await Task.sleep(for: .seconds(scheduled.timeIntervalSinceNow)) }
        try Task.checkCancellation()
        var parts = URLComponents(string: "https://api.deezer.com/search/artist")!
        parts.queryItems = [URLQueryItem(name: "q", value: name), URLQueryItem(name: "limit", value: "25")]
        return try Self.deezerArtist(try await request(parts.url!), name: name)
    }

    private func request(_ url: URL, body: Data? = nil, token: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("en", forHTTPHeaderField: "Accept-Language")
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 404 { return Data("{}".utf8) }
        guard (200..<300).contains(response.statusCode), data.count <= 4 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func deezerToken() async throws -> String {
        if let anonymousToken, tokenExpiration > Date() { return anonymousToken }
        struct Response: Decodable { let jwt: String }
        let data = try await request(URL(string: "https://auth.deezer.com/login/anonymous?jo=p&rto=c")!)
        let response = try JSONDecoder().decode(Response.self, from: data)
        let parts = response.jwt.split(separator: ".")
        guard parts.count == 3 else { throw URLError(.badServerResponse) }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let payload = Data(base64Encoded: encoded),
            let claims = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
            let expiration = claims["exp"] as? Double
        else { throw URLError(.badServerResponse) }
        let expiry = Date(timeIntervalSince1970: expiration - 60)
        guard expiry > Date() else { throw URLError(.badServerResponse) }
        anonymousToken = response.jwt
        tokenExpiration = expiry
        return response.jwt
    }

    public struct DeezerArtist: Decodable, Sendable {
        public let id: Int
        public let name: String
        let nb_fan: Int?
        let picture_xl: String?
        let picture_big: String?
        let picture_medium: String?
        var credit: ArtistProfileCredit { ArtistProfileCredit(name: "Deezer") }
        var profile: ArtistProfile {
            let photo = [picture_xl, picture_big, picture_medium].compactMap { ArtistProfileClient.https($0) }
                .first { !$0.absoluteString.contains("/images/artist//") }
            return ArtistProfile(name: name, photoURL: photo, photoCredit: photo == nil ? nil : credit)
        }
    }

    public static func deezerArtist(_ data: Data, name: String) throws -> DeezerArtist? {
        struct Response: Decodable { let data: [DeezerArtist]?; let error: APIError? }
        struct APIError: Decodable { let code: Int? }
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.error != nil { throw URLError(.badServerResponse) }
        return response.data?.filter { normalized($0.name) == normalized(name) && $0.id > 0 }
            .sorted { a, b in a.nb_fan == b.nb_fan ? a.id < b.id : (a.nb_fan ?? 0) > (b.nb_fan ?? 0) }.first
    }

    /// The titles or names in a list of songs or artists.
    static func deezerNames(_ data: Data) throws -> [String] {
        struct Item: Decodable { let title: String?; let name: String? }
        struct Response: Decodable { let data: [Item]?; let error: APIError? }
        struct APIError: Decodable { let code: Int? }
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.error != nil { throw URLError(.badServerResponse) }
        return (response.data ?? []).compactMap { $0.title ?? $0.name }
    }

    public static func deezerBiography(_ data: Data) throws -> String? {
        struct Bio: Decodable { let full: String? }
        struct Artist: Decodable { let bio: Bio? }
        struct Content: Decodable { let artist: Artist? }
        struct Response: Decodable { let data: Content?; let errors: [APIError]? }
        struct APIError: Decodable { let message: String? }
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.errors?.isEmpty == false { throw URLError(.badServerResponse) }
        return plain(response.data?.artist?.bio?.full)
    }

    public static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func https(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https", url.host != nil, url.user == nil,
            url.password == nil
        else { return nil }
        return url
    }
    private static func plain(_ value: String?) -> String? {
        guard var text = value else { return nil }
        text = text.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:p|div)>"#, with: "\n\n", options: .regularExpression)
        .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    /// Decodes each entity once, so "&amp;lt;" becomes the literal text "&lt;".
    private static func decodeEntities(_ text: String) -> String {
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        var result = ""
        var rest = text[...]
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            let body = rest[rest.index(after: ampersand)...]
            if let semicolon = body.prefix(10).firstIndex(of: ";") {
                let name = String(body[..<semicolon])
                var decoded = named[name]
                if decoded == nil, name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value =
                        digits.first == "x" || digits.first == "X"
                        ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
                    decoded = value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                }
                if let decoded {
                    result += decoded
                    rest = body[body.index(after: semicolon)...]
                    continue
                }
            }
            result += "&"
            rest = body
        }
        return result + rest
    }
}
