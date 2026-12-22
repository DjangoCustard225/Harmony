import Foundation

/// Splits long sorted lists for screens that can't scroll freely, such as the car's.
public enum ListSections {
    public struct Section: Equatable, Sendable {
        public let letter: String
        public let range: Range<Int>
    }

    /// The letter a name is filed under: its first letter without accents, or "#" for anything else.
    public static func letter(for name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first, first.isLetter else { return "#" }
        let plain = String(first).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        return plain.uppercased().first.map(String.init) ?? "#"
    }

    /// Runs of neighbouring names filed under the same letter, in the given order.
    public static func byLetter(_ names: [String]) -> [Section] {
        var sections: [Section] = []
        for (index, name) in names.enumerated() {
            let letter = letter(for: name)
            if let last = sections.last, last.letter == letter {
                sections[sections.count - 1] = Section(letter: letter, range: last.range.lowerBound..<index + 1)
            } else {
                sections.append(Section(letter: letter, range: index..<index + 1))
            }
        }
        return sections
    }

    /// `range` cut into at most `limit` pieces whose sizes differ by one at most.
    public static func pieces(of range: Range<Int>, limit: Int) -> [Range<Int>] {
        guard !range.isEmpty, limit > 0 else { return [] }
        let count = min(limit, range.count)
        return (0..<count).map { piece in
            let start = range.lowerBound + range.count * piece / count
            let end = range.lowerBound + range.count * (piece + 1) / count
            return start..<end
        }
    }
}
