import HarmonyCore
import SwiftUI

/// Something in an alphabetical list: what it's filed under, and what its row is identified by.
struct IndexedName: Sendable {
    let name, id: String
}

extension View {
    /// Adds letters along the right edge of a long alphabetical list, which jump to the names that start with them.
    /// `names` gives all of them in the list's order, and is asked again, off the main thread, when `id` changes.
    func letterIndex(id: some Hashable & Sendable, names: @escaping @Sendable () -> [IndexedName]) -> some View {
        modifier(LetterIndexed(id: id, names: names))
    }
}

private struct LetterIndexed<ID: Hashable & Sendable>: ViewModifier {
    let id: ID
    let names: @Sendable () -> [IndexedName]
    @State private var entries: [LetterIndex.Entry] = []

    func body(content: Content) -> some View {
        ScrollViewReader { reader in
            content.overlay {
                if entries.count > 1 {
                    LetterIndex(entries: entries) { reader.scrollTo($0, anchor: .top) }
                }
            }
        }
        .task(id: id) {
            let found = await Self.entries(names)
            if !Task.isCancelled, found != entries { entries = found }
        }
    }

    @concurrent private static func entries(_ names: @Sendable () -> [IndexedName]) async -> [LetterIndex.Entry] {
        let names = names()
        // Shorter lists are quicker to scroll through.
        guard names.count >= 60 else { return [] }
        // Names that start with a symbol can be in two places. The first one is enough.
        var seen = Set<String>()
        return ListSections.byLetter(names.map(\.name)).filter { seen.insert($0.letter).inserted }
            .map { LetterIndex.Entry(letter: $0.letter, id: names[$0.range.lowerBound].id) }
    }
}

/// The column of letters, for tapping or sliding along.
private struct LetterIndex: View {
    struct Entry: Equatable, Sendable {
        let letter: String
        let id: String
    }

    @Environment(\.appTheme) private var theme
    let entries: [Entry]
    let jump: (String) -> Void
    private static let line: CGFloat = 14
    /// Keeps clear of the page's title and the bars at the bottom.
    private static let clearance: CGFloat = 170
    @State private var current: Int?

    var body: some View {
        GeometryReader { geometry in
            let room = max(Self.line * 5, geometry.size.height - 2 * Self.clearance)
            let lines = min(entries.count, Int(room / Self.line)), height = CGFloat(lines) * Self.line
            VStack(spacing: 0) {
                // With too many letters for the screen some aren't shown, but sliding still stops at them.
                ForEach(0..<lines, id: \.self) { line in
                    Text(entries[lines == entries.count ? line : line * (entries.count - 1) / max(1, lines - 1)].letter)
                        .font(.system(size: 11, weight: .semibold)).frame(width: 16, height: Self.line)
                }
            }
            .foregroundStyle(theme.secondary)
            .frame(width: 22, height: height, alignment: .trailing).contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let place = Int(value.location.y / max(1, height) * CGFloat(entries.count))
                        go(to: min(entries.count - 1, max(0, place)))
                    }
                    .onEnded { _ in current = nil }
            )
            .sensoryFeedback(.selection, trigger: current) { _, new in new != nil }
            .accessibilityElement().accessibilityLabel("Section Index")
            .accessibilityValue(current.map { entries[$0].letter } ?? "")
            .accessibilityAdjustableAction { direction in
                let place = current ?? 0
                go(to: direction == .increment ? min(entries.count - 1, place + 1) : max(0, place - 1))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        // Stays put while the page's title shrinks.
        .ignoresSafeArea(.container, edges: .vertical).ignoresSafeArea(.keyboard)
    }

    private func go(to place: Int) {
        guard place != current else { return }
        current = place
        jump(entries[place].id)
    }
}
