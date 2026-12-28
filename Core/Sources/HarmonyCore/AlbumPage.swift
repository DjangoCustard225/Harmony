import Foundation

/// What Apple Music's page has for an album.
public struct AlbumPage: Codable, Equatable, Sendable {
    public var motion: AlbumMotion?
    /// A few sentences about the album, with some HTML. Many albums have none.
    public var notes: String?
    /// The day it came out, at midnight in Greenwich.
    public var released: Date?
    /// Who holds the rights to the recordings, such as "An EMI release; ℗ 2021 Mercury Records Limited".
    public var copyright: String?
    /// The page with the moving cover, which doesn't have to be searched for again.
    public var address: URL?

    init() {}

    init(inPage data: Data) {
        let sections = ApplePage.sections(of: data), top = ApplePage.items(of: sections.first).first
        motion = top.flatMap(AlbumMotion.init)
        let text = (top?["modalPresentationDescriptor"] as? [String: Any])?["paragraphText"] as? String
        notes = text.flatMap { StyledText(html: $0).plain.isEmpty ? nil : $0 }
        // Below the songs: "March 4, 2003", "12 songs, 48 minutes" and "℗ 2003 The Bicycle Music Company".
        let footer =
            sections.lazy.flatMap(ApplePage.items)
            .first { ($0["id"] as? String)?.hasPrefix("tracklist-footer") == true }?["description"] as? String
        let lines = footer?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        released = lines.first.flatMap(Self.day)
        copyright = lines.dropFirst().first { $0.contains("℗") || $0.contains("©") }
    }

    /// What another edition's page has that this one lacks.
    func filled(from other: AlbumPage) -> AlbumPage {
        var result = self
        result.motion = motion ?? other.motion
        if motion == nil, other.motion != nil { result.address = other.address }
        result.notes = notes ?? other.notes
        result.released = released ?? other.released
        result.copyright = copyright ?? other.copyright
        return result
    }

    private static func day(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "MMMM d, yyyy"
        return format.date(from: text)
    }
}

/// Text with the bold and italic parts Apple Music gives it, such as the names of albums.
public struct StyledText: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold = false
        public var italic = false
    }
    public private(set) var runs: [Run] = []
    public var plain: String { runs.map(\.text).joined() }

    public init(html: String) {
        var rest = ArtistProfileClient.withoutBlocks(html).trimmingCharacters(in: .whitespacesAndNewlines)[...]
        var bold = 0
        var italic = 0
        func text(_ part: Substring) -> Run {
            Run(text: ArtistProfileClient.decodeEntities(String(part)), bold: bold > 0, italic: italic > 0)
        }
        while let tag = rest.range(of: "<[^>]*>", options: .regularExpression) {
            let before = text(rest[..<tag.lowerBound])
            if !before.text.isEmpty { runs.append(before) }
            let name = rest[tag].dropFirst().dropLast().lowercased()
            let change = name.hasPrefix("/") ? -1 : 1
            switch name.trimmingPrefix("/").prefix(while: \.isLetter) {
            case "b", "strong": bold = max(0, bold + change)
            case "i", "em": italic = max(0, italic + change)
            default: break
            }
            rest = rest[tag.upperBound...]
        }
        let last = text(rest)
        if !last.text.isEmpty { runs.append(last) }
    }
}
