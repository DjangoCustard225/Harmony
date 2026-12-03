import Foundation

/// The service a biography or photo came from.
public struct ArtistProfileCredit: Codable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
}

public struct ArtistProfile: Codable, Sendable {
    public var name: String
    public var biography: String?
    public var biographyCredit: ArtistProfileCredit?
    public var photoURL: URL?
    public var photoCredit: ArtistProfileCredit?
    public init(
        name: String, biography: String? = nil, biographyCredit: ArtistProfileCredit? = nil,
        photoURL: URL? = nil, photoCredit: ArtistProfileCredit? = nil
    ) {
        self.name = name; self.biography = biography; self.biographyCredit = biographyCredit
        self.photoURL = photoURL; self.photoCredit = photoCredit
    }
    /// Remove fields from providers that Harmony no longer uses when reading older caches.
    public var musicServiceSourcesOnly: ArtistProfile? {
        let allowed: Set<String> = ["Apple Music"]
        var result = self
        if !allowed.contains(biographyCredit?.name ?? "") { result.biography = nil; result.biographyCredit = nil }
        if !allowed.contains(photoCredit?.name ?? "") { result.photoURL = nil; result.photoCredit = nil }
        return result.hasContent ? result : nil
    }
    public var hasContent: Bool { biography != nil || photoURL != nil }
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
