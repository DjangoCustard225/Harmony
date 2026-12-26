import Foundation

/// What Apple Music's page has for an album.
public struct AlbumPage: Codable, Equatable, Sendable {
    public var motion: AlbumMotion?
    /// A few sentences about the album, with some HTML. Many albums have none.
    public var notes: String?

    public init(motion: AlbumMotion? = nil, notes: String? = nil) {
        self.motion = motion
        self.notes = notes
    }

    init(inPage data: Data) {
        let top = ApplePage.items(of: ApplePage.sections(of: data).first).first
        motion = top.flatMap(AlbumMotion.init)
        let text = (top?["modalPresentationDescriptor"] as? [String: Any])?["paragraphText"] as? String
        notes = text.flatMap { StyledText(html: $0).plain.isEmpty ? nil : $0 }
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
