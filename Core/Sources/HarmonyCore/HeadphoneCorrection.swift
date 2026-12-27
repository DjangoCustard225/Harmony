import Foundation

/// Reads equalizer settings written for Equalizer APO, the format AutoEq and most measuring tools export.
public enum EqualizerFile {
    public enum Problem: Error, Equatable {
        case noBands
        case tooManyBands(Int)
    }

    /// Lines such as `Filter 1: ON PK Fc 105 Hz Gain -2.6 dB Q 1.09`. Its preamp is left out: Harmony works out its own.
    public static func bands(from text: String) throws -> [EqualizerBand] {
        let bands = text.split(whereSeparator: \.isNewline).compactMap { band(String($0)) }
        guard !bands.isEmpty else { throw Problem.noBands }
        guard bands.count <= Equalizer.maximumBands else { throw Problem.tooManyBands(bands.count) }
        return bands
    }

    private static func band(_ line: String) -> EqualizerBand? {
        let words = line.split(whereSeparator: \.isWhitespace).map { $0.uppercased() }
        guard words.first?.hasPrefix("FILTER") == true, let on = words.firstIndex(of: "ON"), on + 1 < words.count
        else { return nil }
        func value(_ name: String) -> Double? {
            guard let index = words.firstIndex(of: name), index + 1 < words.count else { return nil }
            return Double(words[index + 1].replacingOccurrences(of: ",", with: "."))
        }
        let kind: EqualizerBand.Kind
        switch words[on + 1] {
        case "PK", "PEQ", "MODAL": kind = .bell
        case "LS", "LSC", "LSQ": kind = .lowShelf
        case "HS", "HSC", "HSQ": kind = .highShelf
        case "HP", "HPQ": kind = .lowCut
        case "LP", "LPQ": kind = .highCut
        default: return nil
        }
        guard let frequency = value("FC"), frequency > 0 else { return nil }
        let gain = value("GAIN") ?? 0
        guard !kind.hasGain || gain != 0 else { return nil }
        return EqualizerBand(
            kind, frequency: frequency, gain: kind.hasGain ? gain : 0, q: value("Q") ?? 0.5.squareRoot())
    }
}

/// Headphones AutoEq has worked out a correction for.
public struct MeasuredHeadphones: Hashable, Sendable {
    public let name: String
    /// Who measured them. The same headphones can have several measurements.
    public let source: String
    /// Where the correction is, below AutoEq's results, percent-encoded.
    let path: String
    private let searchable: String

    init(name: String, source: String, path: String) {
        self.name = name
        self.source = source
        self.path = path
        searchable = Self.simplified(name)
    }

    private static let results = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"
    public static let list = URL(string: results + "INDEX.md")!

    public var correction: URL? {
        guard let folder = path.removingPercentEncoding, let title = folder.split(separator: "/").last else {
            return nil
        }
        let file = "\(folder)/\(title) ParametricEQ.txt"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "+;")
        return file.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: Self.results + $0) }
    }

    /// Reads AutoEq's list, whose lines look like `- [Name](./source/type/Name) by source on rig`.
    public static func all(in index: String) -> [MeasuredHeadphones] {
        index.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("- ["), let middle = line.range(of: "](./"),
                let end = line.range(of: ") by ", options: .backwards), middle.upperBound < end.lowerBound
            else { return nil }
            let name = line[line.index(line.startIndex, offsetBy: 3)..<middle.lowerBound]
            return MeasuredHeadphones(
                name: String(name), source: String(line[end.upperBound...]),
                path: String(line[middle.upperBound..<end.lowerBound]))
        }
    }

    /// Those whose names have every word of `query`, with names that start with it first.
    public static func matching(_ query: String, in all: [MeasuredHeadphones]) -> [MeasuredHeadphones] {
        let query = simplified(query), words = query.split(separator: " ")
        guard !words.isEmpty else { return all }
        let found = all.filter { headphones in words.allSatisfy { headphones.searchable.contains($0) } }
        return found.filter { $0.searchable.hasPrefix(query) } + found.filter { !$0.searchable.hasPrefix(query) }
    }

    private static func simplified(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
    }
}
