import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Finds an artist's English Wikipedia article and returns its opening paragraphs.
///
/// Wikidata picks the article: its search lists items with a short description, so a band
/// called "Nirvana" can be told apart from the Buddhist idea. Only the artist's name is sent.
public actor WikipediaClient {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func biography(for name: String) async throws -> ArtistBiography? {
        let key = ArtistProfileText.normalized(name)
        guard !key.isEmpty, key != "unknown artist", let searchURL = Self.searchURL(name: name) else { return nil }
        let ids = try Self.musicalItems(inSearch: try await get(searchURL), name: name)
        guard !ids.isEmpty, let linksURL = Self.articlesURL(ids: ids),
            let title = try Self.firstArticle(inEntities: try await get(linksURL), order: ids),
            let extractURL = Self.extractURL(title: title)
        else { return nil }
        return try Self.biography(inExtract: try await get(extractURL))
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // Wikimedia asks apps to say who they are.
        request.setValue("Harmony (https://github.com/DjangoCustard225/Harmony)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
            data.count <= 4 * 1024 * 1024
        else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Requests

    public static func searchURL(name: String) -> URL? {
        url(
            "https://www.wikidata.org/w/api.php",
            [
                ("action", "wbsearchentities"), ("format", "json"), ("language", "en"), ("uselang", "en"),
                ("type", "item"), ("limit", "10"), ("search", name),
            ])
    }

    public static func articlesURL(ids: [String]) -> URL? {
        url(
            "https://www.wikidata.org/w/api.php",
            [
                ("action", "wbgetentities"), ("format", "json"), ("props", "sitelinks"), ("sitefilter", "enwiki"),
                ("ids", ids.joined(separator: "|")),
            ])
    }

    public static func extractURL(title: String) -> URL? {
        url(
            "https://en.wikipedia.org/w/api.php",
            [
                ("action", "query"), ("format", "json"), ("formatversion", "2"), ("prop", "extracts|info"),
                ("exintro", "1"), ("explaintext", "1"), ("inprop", "url"), ("redirects", "1"), ("titles", title),
            ])
    }

    private static func url(_ base: String, _ items: [(String, String)]) -> URL? {
        var parts = URLComponents(string: base)
        parts?.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // A literal "+" would be read as a space, as in "Florence + the Machine".
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url
    }

    // MARK: Responses

    /// Wikidata items named `name` whose description says they make music, best match first.
    public static func musicalItems(inSearch data: Data, name: String) throws -> [String] {
        struct Response: Decodable { let search: [Item]? }
        struct Item: Decodable {
            struct Match: Decodable { let text: String? }
            let id: String
            let label: String?
            let description: String?
            let match: Match?
        }
        let key = ArtistProfileText.normalized(name)
        let items = try JSONDecoder().decode(Response.self, from: data).search ?? []
        return Array(
            items.filter { item in
                [item.label, item.match?.text].contains { $0.map(ArtistProfileText.normalized) == key }
                    && isMusical(item.description)
            }.map(\.id).prefix(5))
    }

    /// Whether a Wikidata description is about a musician or a band.
    public static func isMusical(_ description: String?) -> Bool {
        guard let description = description?.lowercased() else { return false }
        let words = Set(description.split { !$0.isLetter }.map(String.init))
        let musical: Set<String> = [
            "singer", "rapper", "band", "musician", "songwriter", "music", "musical", "dj", "composer", "duo",
            "trio", "vocalist", "guitarist", "drummer", "pianist", "bassist", "orchestra", "violinist", "cellist",
            "saxophonist", "trumpeter", "keyboardist", "beatmaker", "choir",
        ]
        // "Group" alone could be a company, so it needs a style beside it, as in "girl group".
        let styles: Set<String> = [
            "girl", "boy", "pop", "rock", "vocal", "idol", "hip", "rap", "folk", "metal", "punk", "jazz", "dance",
            "indie", "soul", "gospel", "country",
        ]
        let group = words.contains("group") && !words.isDisjoint(with: styles)
        return !words.isDisjoint(with: musical) || group || description.contains("record producer")
    }

    /// The English article title of the first item in `order` that has one.
    public static func firstArticle(inEntities data: Data, order: [String]) throws -> String? {
        struct Response: Decodable { let entities: [String: Entity]? }
        struct Entity: Decodable {
            struct Link: Decodable { let title: String? }
            let sitelinks: [String: Link]?
        }
        let entities = try JSONDecoder().decode(Response.self, from: data).entities ?? [:]
        return order.lazy.compactMap { entities[$0]?.sitelinks?["enwiki"]?.title }.first
    }

    /// The article's introduction as plain paragraphs, with a link to the article.
    public static func biography(inExtract data: Data) throws -> ArtistBiography? {
        struct Response: Decodable {
            struct Query: Decodable { let pages: [Page]? }
            let query: Query?
        }
        struct Page: Decodable {
            let extract: String?
            let fullurl: String?
            let missing: Bool?
        }
        guard let page = try JSONDecoder().decode(Response.self, from: data).query?.pages?.first,
            page.missing != true, let extract = page.extract
        else { return nil }
        let paragraphs = extract.components(separatedBy: .newlines)
            .map { tidy($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return nil }
        let link = page.fullurl.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return ArtistBiography(text: paragraphs.joined(separator: "\n\n"), articleURL: link)
    }

    /// Removes what's left of pronunciation guides once Wikipedia drops their audio and markup:
    /// "Björk Guðmundsdóttir  (, BYURK, Icelandic: [pjœr̥k] ; born 1965)" becomes
    /// "Björk Guðmundsdóttir (born 1965)".
    static func tidy(_ paragraph: String) -> String {
        paragraph
            .replacingOccurrences(of: #"\(\s*[,;][^()]*?;\s*"#, with: "(", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\(\s*[,;]?\s*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
    }
}
