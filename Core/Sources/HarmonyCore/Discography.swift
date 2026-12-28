import Foundation

/// A date that may be only a year, or a year and a month.
public struct ReleaseDate: Codable, Hashable, Sendable {
    public let year: Int
    public let month: Int?
    public let day: Int?

    public init(year: Int, month: Int? = nil, day: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Reads a tag such as "2020", "2020-09" or "2020-09-18T07:00:00Z".
    public init?(tag: String?) {
        guard let tag else { return nil }
        let parts = tag.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, first.count == 4, let year = Int(first), year > 0 else { return nil }
        func part(_ index: Int, _ range: ClosedRange<Int>) -> Int? {
            parts.indices.contains(index) ? Int(parts[index]).flatMap { range.contains($0) ? $0 : nil } : nil
        }
        self.year = year
        month = part(1, 1...12)
        day = month == nil ? nil : part(2, 1...31)
    }

    fileprivate var order: Int { year * 10_000 + (month ?? 0) * 100 + (day ?? 0) }
}

/// An artist's albums sorted onto the shelves of their page, the newest first.
public struct Discography: Sendable {
    public private(set) var albums: [Album] = []
    public private(set) var singles: [Album] = []
    public private(set) var compilations: [Album] = []
    /// Other artists' albums this one plays on.
    public private(set) var appearsOn: [Album] = []
    /// Everything by the artist, the newest first.
    public private(set) var own: [Album] = []
    /// Every song by the artist, then the ones they appear on.
    public private(set) var songs: [Song] = []

    public init() {}

    /// Sorts out the artist's albums from the whole library's.
    public init(of artist: Artist, in library: [Album]) {
        let name = ArtistCredits.key(artist.name)
        var guests: [Song] = []
        for album in Self.newestFirst(library) {
            guard album.artistId == artist.id else {
                let credited = album.songs.filter { ArtistCredits.names($0.artistName).contains(name) }
                if !credited.isEmpty { appearsOn.append(album) }
                guests += credited
                continue
            }
            own.append(album)
            songs += album.songs
            let title = album.name.lowercased()
            if album.isCompilation || album.releaseTypes.contains("compilation") {
                compilations.append(album)
            } else if !album.releaseTypes.isDisjoint(with: ["single", "ep"]) || title.hasSuffix(" - single")
                || title.hasSuffix(" ep")
            {
                singles.append(album)
            } else {
                albums.append(album)
            }
        }
        songs += guests
    }

    /// The latest release whose date is known.
    public var latest: Album? { Self.newestFirst(albums + singles).first { $0.released != nil } }

    /// Albums without a date come last, in the order they were given.
    private static func newestFirst(_ albums: [Album]) -> [Album] {
        albums.enumerated().sorted { first, second in
            let dates = (first.element.released?.order ?? 0, second.element.released?.order ?? 0)
            return dates.0 == dates.1 ? first.offset < second.offset : dates.0 > dates.1
        }.map(\.element)
    }
}

/// The artists named in a song's artist tag, such as "A; B" or "A feat. B & C".
public enum ArtistCredits {
    /// Every name in the tag, along with the whole tag, ready to compare with `key`.
    public static func names(_ credit: String) -> Set<String> {
        let whole = key(credit)
        var names: Set<String> = [whole]
        for part in whole.components(separatedBy: ";") {
            let sides = part.replacing(guest, with: "\n").components(separatedBy: "\n")
            names.insert(trimmed(sides[0]))
            // Only guests are split at "&" and commas, which can be part of a band's own name.
            for guests in sides.dropFirst() {
                names.insert(trimmed(guests))
                for name in guests.replacingOccurrences(of: " & ", with: ",").split(separator: ",") {
                    names.insert(trimmed(String(name)))
                }
            }
        }
        names.remove("")
        return names
    }

    public static func key(_ name: String) -> String { ArtistProfileClient.normalized(name) }

    nonisolated(unsafe) private static let guest = #/\s*[(\[]?\b(?:feat\.?|ft\.?|featuring)\s+/#
    private static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]")))
    }
}

/// What listeners play most by an artist, and whom else they play.
public struct ArtistCharts: Codable, Equatable, Sendable {
    /// Song titles, the most popular first.
    public var songs: [String]
    public var similar: [String]

    public init(songs: [String], similar: [String]) {
        self.songs = songs
        self.similar = similar
    }

    /// The charted songs that are in the library, in the chart's order.
    public func songs(in library: [Song]) -> [Song] {
        var byTitle: [String: Song] = [:]
        for song in library {
            let title = Self.key(song.title)
            if byTitle[title] == nil { byTitle[title] = song }
        }
        return songs.compactMap { byTitle.removeValue(forKey: Self.key($0)) }
    }

    /// The similar artists that are in the library, the most similar first.
    public func similar(in library: [Artist]) -> [Artist] {
        let byName = Dictionary(
            library.map { (ArtistCredits.key($0.name), $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return similar.compactMap { byName[ArtistCredits.key($0)] }.filter { seen.insert($0.id).inserted }
    }

    /// A title without what differs between releases of a song: guests, remaster notes and punctuation.
    static func key(_ title: String) -> String {
        let plain = ArtistCredits.key(title).replacing(extras, with: "")
        let letters = plain.filter { $0.isLetter || $0.isNumber }
        // A title that's nothing but extras or symbols is compared as it is.
        return letters.isEmpty ? ArtistCredits.key(title) : letters
    }
    nonisolated(unsafe) private static let extras =
        #/\s*[(\[](?:feat|ft|featuring|with)\b[^)\]]*[)\]]|\s+(?:feat|ft)\.\s.*$|\s*[(\[][^)\]]*\bremaster(?:ed)?\b[^)\]]*[)\]]|\s+-\s+(?:[^-]*\s)?remaster(?:ed)?\b.*$/#
}
