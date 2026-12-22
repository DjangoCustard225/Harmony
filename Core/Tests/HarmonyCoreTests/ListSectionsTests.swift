import XCTest
@testable import HarmonyCore

final class ListSectionsTests: XCTestCase {
    func testLettersIgnoreCaseAccentsAndPunctuation() {
        XCTAssertEqual(ListSections.letter(for: " élan"), "E")
        XCTAssertEqual(ListSections.letter(for: "abba"), "A")
        XCTAssertEqual(ListSections.letter(for: "99 Problems"), "#")
        XCTAssertEqual(ListSections.letter(for: "(Untitled)"), "#")
        XCTAssertEqual(ListSections.letter(for: ""), "#")
        // Index titles hold one character.
        XCTAssertEqual(ListSections.letter(for: "ßeta").count, 1)
        XCTAssertEqual(ListSections.letter(for: "東京"), "東")
    }

    func testSectionsCoverEveryNameInOrder() {
        let sections = ListSections.byLetter(["1999", "Aria", "Élan", "echo", "Zed"])
        XCTAssertEqual(sections.map(\.letter), ["#", "A", "E", "Z"])
        XCTAssertEqual(sections.map(\.range), [0..<1, 1..<2, 2..<4, 4..<5])
        XCTAssertTrue(ListSections.byLetter([]).isEmpty)
    }

    func testPiecesCoverTheRangeEvenly() {
        for (range, limit) in [(0..<1000, 11), (5..<17, 5), (0..<3, 10), (90..<181, 90)] {
            let pieces = ListSections.pieces(of: range, limit: limit)
            XCTAssertLessThanOrEqual(pieces.count, limit)
            XCTAssertEqual(pieces.flatMap { Array($0) }, Array(range))
            let sizes = pieces.map(\.count)
            XCTAssertLessThanOrEqual(sizes.max()! - sizes.min()!, 1)
        }
        XCTAssertTrue(ListSections.pieces(of: 0..<0, limit: 5).isEmpty)
        XCTAssertTrue(ListSections.pieces(of: 0..<5, limit: 0).isEmpty)
    }
}
