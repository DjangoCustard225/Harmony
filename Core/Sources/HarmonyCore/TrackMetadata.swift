import Foundation

/// Retains every textual tag, including repeated values and fields not used by the library UI.
public struct TrackMetadata: Codable, Sendable {
    public var tags: [String: [String]] = [:]
    public var sampleRate: Int?
    public var channels: Int?
    public var bitsPerSample: Int?
    public var duration: Double?
    public var fileSize: Int64?

    public init(tags: [String: [String]] = [:]) { self.tags = tags }
    public mutating func append(_ value: String, for key: String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = key.uppercased()
        if !(tags[key] ?? []).contains(value) { tags[key, default: []].append(value) }
    }
    public func values(_ names: String...) -> [String] { values(for: names) }
    private func values(for names: [String]) -> [String] {
        for name in names {
            let key = Self.normalized(name)
            // Albums read a year and genre from every song, so only the matching keys are sorted.
            let values = tags.keys.filter { Self.matches($0, key) }.sorted()
                .flatMap { tags[$0] ?? [] }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !values.isEmpty { return values }
        }
        return []
    }
    /// Whether `tag` normalizes to `key` (already normalized). ASCII names, which is nearly all of
    /// them, are compared byte by byte without building a new string.
    private static func matches(_ tag: String, _ key: String) -> Bool {
        var expected = key.utf8.makeIterator()
        for byte in tag.utf8 {
            let upper: UInt8
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): upper = byte
            case UInt8(ascii: "a")...UInt8(ascii: "z"): upper = byte - 32
            case 0x80...: return normalized(tag) == key
            default: continue
            }
            guard expected.next() == upper else { return false }
        }
        return expected.next() == nil
    }
    /// The tags without copies the reader once kept under each format's own key (such as
    /// "ID3/TPE1" beside "ARTIST"). Lookups never use those keys, and they doubled the library's size.
    public func compacted() -> TrackMetadata {
        guard hasFormatKeys else { return self }
        let known = Set(tags.filter { !Self.isFormatKey($0.key) }.values.joined())
        var copy = self
        copy.tags = tags.filter { !Self.isFormatKey($0.key) || !$0.value.allSatisfy(known.contains) }
        return copy
    }
    var hasFormatKeys: Bool { tags.keys.contains(where: Self.isFormatKey) }
    private static func isFormatKey(_ key: String) -> Bool { key.utf8.contains(UInt8(ascii: "/")) }

    public func text(_ names: String...) -> String? {
        let result = values(for: names)
        return result.isEmpty ? nil : result.joined(separator: "; ")
    }
    public func number(_ names: String...) -> Int? {
        values(for: names).first.flatMap {
            Int($0.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "")
        }
    }
    public var title: String? { text("TITLE") }
    public var artist: String? { text("ARTIST", "PERFORMER") }
    public var albumArtist: String? { text("ALBUMARTIST", "ALBUM ARTIST", "BAND") }
    public var album: String? { text("ALBUM") }
    public var track: Int? { number("TRACKNUMBER", "TRACK") }
    public var disc: Int? { number("DISCNUMBER", "DISC", "DISK") }
    public var year: Int? {
        guard let date = text("DATE", "YEAR", "RELEASEDATE") else { return nil }
        return Int(date.prefix(4))
    }
    /// When the music first came out, or else when this edition did.
    public var released: ReleaseDate? {
        ReleaseDate(tag: values("ORIGINALDATE", "ORIGINALYEAR").first)
            ?? ReleaseDate(tag: values("DATE", "YEAR", "RELEASEDATE").first)
    }
    /// Such as "album", "single" or "compilation", in lower case.
    public var releaseTypes: Set<String> {
        Set(
            values("RELEASETYPE", "MUSICBRAINZALBUMTYPE").flatMap { $0.split(whereSeparator: { ";/,".contains($0) }) }
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    public var isCompilation: Bool { ["1", "true", "yes"].contains(values("COMPILATION").first?.lowercased()) }
    public var genre: String? { text("GENRE") }
    public var lyrics: String? { text("SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS", "UNSYNCHRONIZEDLYRICS") }
    private static func normalized(_ value: String) -> String {
        String(value.uppercased().filter { $0.isLetter || $0.isNumber })
    }
}
