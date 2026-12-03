import Foundation

/// The service a photo came from.
public struct ArtistProfileCredit: Codable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
}

/// An artist's photo from Apple Music.
public struct ArtistProfile: Codable, Sendable {
    public var name: String
    public var photoURL: URL?
    public var photoCredit: ArtistProfileCredit?
    public init(name: String, photoURL: URL? = nil, photoCredit: ArtistProfileCredit? = nil) {
        self.name = name; self.photoURL = photoURL; self.photoCredit = photoCredit
    }
    /// Drops photos from services Harmony no longer uses when reading older caches.
    public var supportedSourcesOnly: ArtistProfile? {
        photoURL != nil && photoCredit?.name == "Apple Music" ? self : nil
    }
}

/// The opening of an artist's Wikipedia article.
public struct ArtistBiography: Codable, Sendable, Equatable {
    public var text: String
    /// The article, which Wikipedia's licence asks to link back to.
    public var articleURL: URL?
    public init(text: String, articleURL: URL?) { self.text = text; self.articleURL = articleURL }
}

/// Text helpers for artist lookups.
public enum ArtistProfileText {
    public static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    /// Text with any HTML tags removed and entities decoded, or nil when nothing is left.
    public static func plain(_ value: String?) -> String? {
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
