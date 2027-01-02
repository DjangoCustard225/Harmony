import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// What Apple Music's page says about an artist.
public struct ArtistProfile: Codable, Equatable, Sendable {
    public var name: String
    public var biography: String?
    public var charts: ArtistCharts?
    public var photoURL: URL?
    /// Apple Music's background colour for the photo, as six hexadecimal digits.
    public var photoColor: String?
    /// The artist's name in their own lettering, as a transparent picture.
    public var logoURL: URL?
    /// Their page, which doesn't have to be searched for again.
    public var page: URL?
    public init(name: String) { self.name = name }

    /// What was known before and this one lacks, such as when Apple Music's page has a new layout that can only
    /// partly be read.
    public func filled(from known: ArtistProfile?) -> ArtistProfile {
        guard let known else { return self }
        var result = self
        result.biography = biography ?? known.biography
        result.charts = charts ?? known.charts
        if photoURL == nil {
            result.photoURL = known.photoURL
            result.photoColor = known.photoColor
        } else if photoURL == known.photoURL {
            result.photoColor = photoColor ?? known.photoColor
        }
        result.logoURL = logoURL ?? known.logoURL
        result.page = page ?? known.page
        return result
    }

    /// The pictures of a profile saved by an earlier version, whose texts and some photos came from elsewhere.
    public var applePicturesOnly: ArtistProfile? {
        var result = ArtistProfile(name: name)
        if photoURL?.host?.hasSuffix(".mzstatic.com") == true {
            result.photoURL = photoURL
            result.photoColor = photoColor
        }
        result.logoURL = logoURL
        return result.photoURL == nil && result.logoURL == nil ? nil : result
    }
}

extension URLRequest {
    /// Keeps a request for something no one asked for yet off mobile data, and behind the ones someone waits for.
    public mutating func yieldIfAhead() {
        guard ArtistProfileClient.isAhead else { return }
        #if !canImport(FoundationNetworking)
            allowsExpensiveNetworkAccess = false
            allowsConstrainedNetworkAccess = false
            networkServiceType = .background
        #endif
    }
}

/// Artists and moving covers from Apple Music's public pages.
public actor ArtistProfileClient {
    /// On while things are looked up before anyone asks for them. That only uses Wi-Fi, after everything else.
    @TaskLocal public static var isAhead = false

    private let session: URLSession
    /// When Apple was last searched, to stay under the 20 searches a minute it allows.
    private var appleSearches: [Date] = []
    private var clipFiles: [URL: URL] = [:]
    private static let appleSearchesPerMinute = 15
    public init(session: URLSession = .shared) { self.session = session }

    /// What Apple Music has on an artist, or nil when it doesn't know the name. The page they were found on before
    /// is `known`.
    public func profile(name: String, known: URL? = nil) async throws -> ArtistProfile? {
        guard !Self.normalized(name).isEmpty, Self.normalized(name) != "unknown artist" else { return nil }
        if let known {
            do { return try await profile(name: name, on: known) } catch let error as URLError {
                // The page is gone or has changed, so the artist is searched for again.
                guard error.code == .badServerResponse else { throw error }
            }
        }
        // Either search can stand in for the other.
        let page: URL?
        do {
            guard let results = try await searchApple("musicArtist", for: name) else {
                throw URLError(.resourceUnavailable)
            }
            page = try Self.applePage(results, name: name)
        } catch {
            page = try await Self.parse(try await searchPage(for: name)) {
                try Self.applePage(inSearch: $0, name: name)
            }
        }
        guard let page else { return nil }
        return try await profile(name: name, on: page)
    }

    private func profile(name: String, on page: URL) async throws -> ArtistProfile {
        var profile = try await Self.parse(try await request(page)) { try Self.profile(name: name, inPage: $0) }
        profile.page = page
        return profile
    }

    /// Reads a page outside the actor, so a long one doesn't hold up other lookups.
    @concurrent private static func parse<Value: Sendable>(
        _ data: Data, _ read: @Sendable (Data) throws -> Value
    ) async throws -> Value {
        try read(data)
    }

    /// The album's moving cover and description, as far as it has them. What was found before is `known`, and stays
    /// where nothing new is found.
    public func album(_ title: String, artist: String, known: AlbumPage? = nil) async throws -> AlbumPage {
        guard !Self.normalized(title).isEmpty, !Self.normalized(artist).isEmpty else { return AlbumPage() }
        let found = try await findAlbum(title, artist: artist, known: known)
        return known.map(found.filled) ?? found
    }

    private func findAlbum(_ title: String, artist: String, known: AlbumPage?) async throws -> AlbumPage {
        // Without a moving cover, another edition may have one by now, which takes a new search.
        if let known, known.motion != nil, let page = known.address {
            let found = try await read(page)
            if found.motion != nil { return found }
        }
        let term = "\(artist) \(title)"
        // The other search below makes up for this one not working.
        let results = try? await searchApple("album", for: term)
        let pages = results.flatMap { try? Self.applePages($0, album: title, artist: artist).prefix(2) } ?? []
        let found = try await read(pages)
        if found.motion != nil { return found }
        // That search leaves out some albums, and the explicit edition of many others, which is often the only
        // one with a moving cover. Apple Music's own search has them.
        let others = try await Self.parse(try await searchPage(for: term)) {
            Self.applePages(inSearch: $0, album: title, artist: artist)
        }
        let tried = Set(pages.map(\.lastPathComponent))
        return found.filled(from: try await read(others.filter { !tried.contains($0.lastPathComponent) }.prefix(2)))
    }

    /// Reads the pages at the same time, since each takes over a second. The first one goes first.
    private func read(_ pages: ArraySlice<URL>) async throws -> AlbumPage {
        guard let page = pages.first else { return AlbumPage() }
        async let second = pages.count > 1 ? read(pages[pages.startIndex + 1]) : nil
        let found = try await read(page)
        guard found.motion == nil, let other = try await second else { return found }
        return found.filled(from: other)
    }

    private func read(_ page: URL) async throws -> AlbumPage {
        var found = try await Self.parse(try await request(page)) { AlbumPage(inPage: $0) }
        found.address = page
        return found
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

    /// The quicker search, or nil after too many of them in the last minute. `searchPage` has no such limit.
    private func searchApple(_ entity: String, for term: String) async throws -> Data? {
        appleSearches.removeAll { $0.timeIntervalSinceNow < -60 }
        guard appleSearches.count < Self.appleSearchesPerMinute else { return nil }
        appleSearches.append(Date())
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name: "term", value: term), URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "10"),
        ]
        return try await request(parts.url!)
    }

    /// Apple Music's own search page.
    private func searchPage(for term: String) async throws -> Data {
        var search = URLComponents(string: "https://music.apple.com/us/search")!
        search.queryItems = [URLQueryItem(name: "term", value: term)]
        return try await request(search.url!)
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

    /// The same on Apple Music's search page. Throws when nothing in the page can be read, which doesn't mean that
    /// there's no such artist.
    static func applePage(inSearch data: Data, name: String) throws -> URL? {
        guard !ApplePage.sections(of: data).isEmpty else { throw URLError(.badServerResponse) }
        return ApplePage.artists(in: data).first { normalized($0.name) == normalized(name) }?.page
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

    /// The first of the artists something is credited to, such as "Elton John" for "Elton John & Dua Lipa".
    private static func leadArtist(_ credit: String) -> String {
        let credit = normalized(credit)
        let others = #"\s*[,;&+]|\s+(feat\.?|ft\.?|featuring|with|and|x)\s"#
        guard let end = credit.range(of: others, options: .regularExpression), end.lowerBound > credit.startIndex
        else { return credit }
        return String(credit[..<end.lowerBound])
    }

    /// The pages of an album on Apple Music's search page.
    static func applePages(inSearch data: Data, album: String, artist: String) -> [URL] {
        editions(of: album, by: artist, in: ApplePage.albums(in: data))
    }

    /// First the albums with this exact title, then its other editions.
    private static func editions(of album: String, by artist: String, in found: [AppleAlbum]) -> [URL] {
        let title = normalized(album), plain = AlbumMotion.plainTitle(album)
        let found = found.filter { $0.page.host == "music.apple.com" }
        let own = found.filter { normalized($0.artist) == normalized(artist) }
        let exact = own.filter { normalized($0.title) == title }
        let others = own.filter { normalized($0.title) != title && AlbumMotion.plainTitle($0.title) == plain }
        // Songs are often tagged with only the first of several artists, or list them differently.
        let joint = found.filter {
            normalized($0.title) == title && normalized($0.artist) != normalized(artist)
                && leadArtist($0.artist) == leadArtist(artist)
        }
        return (exact + others + joint).map(\.page)
    }

    /// Throws when nothing in the page can be read, so what was known before is kept.
    static func profile(name: String, inPage data: Data) throws -> ArtistProfile {
        let sections = ApplePage.sections(of: data), top = ApplePage.items(of: sections.first).first
        var profile = ArtistProfile(name: name)
        profile.photoURL = applePhoto(inPage: data)
        guard top != nil || profile.photoURL != nil else { throw URLError(.badServerResponse) }
        profile.biography = plain(top?["bio"] as? String)
        let charts = ApplePage.charts(in: sections)
        if !charts.songs.isEmpty || !charts.similar.isEmpty { profile.charts = charts }
        profile.logoURL = ApplePage.picture(ApplePage.dictionary(top?["artistLogo"]), as: "900x450bb.png")
        // The page describes several pictures of the artist, among them this one.
        if let photo = profile.photoURL?.deletingLastPathComponent().path {
            let match = top?.values.lazy.compactMap(ApplePage.dictionary).first {
                ApplePage.address($0).flatMap { URL(string: $0)?.path } == photo
            }
            profile.photoColor = match?["bgColor"] as? String
        }
        return profile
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

    private func request(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Harmony/1.0 (https://github.com/DjangoCustard225)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.yieldIfAhead()
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [404, 410].contains(response.statusCode) { return Data("{}".utf8) }
        guard (200..<300).contains(response.statusCode), data.count <= 4 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return data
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
        guard let value else { return nil }
        let text = StyledText(html: value).plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    /// HTML with only the tags inside its paragraphs left.
    static func withoutBlocks(_ html: String) -> String {
        html.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:p|div)>"#, with: "\n\n", options: .regularExpression)
        .replacingOccurrences(of: "\r\n", with: "\n")
    }
    /// Decodes each entity once, so "&amp;lt;" becomes the literal text "&lt;".
    static func decodeEntities(_ text: String) -> String {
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
