import XCTest

@testable import HarmonyCore

final class EqualizerLayoutTests: XCTestCase {
    func testRemovingTheSameBandAgainDoesNothing() throws {
        var layout = EqualizerLayout(EqualizerPreset.flat.bands)
        let first = try XCTUnwrap(layout.selection), others = layout.slots.dropFirst()
        for _ in 0..<5 { layout.remove(first) }
        XCTAssertEqual(layout.slots, Array(others))
        XCTAssertEqual(layout.selection, others.first?.id)
    }

    func testTheLastBandStays() {
        var layout = EqualizerLayout(EqualizerPreset.flat.bands)
        let ids = layout.slots.map(\.id)
        for id in ids + ids { layout.remove(id) }
        XCTAssertEqual(layout.slots.map(\.id), [ids[4]])
        XCTAssertEqual(layout.selection, ids[4])
        XCTAssertFalse(layout.canRemove)
        layout.add()
        XCTAssertTrue(layout.canRemove)
        XCTAssertEqual(layout.selection, layout.slots[1].id)
        XCTAssertFalse(ids.contains(layout.slots[1].id), "a new band must not answer to a removed one's number")
    }

    func testRemovingTheLastPicksTheOneBefore() {
        var layout = EqualizerLayout(EqualizerPreset.flat.bands)
        layout.select(layout.slots[4].id)
        layout.remove(layout.slots[4].id)
        XCTAssertEqual(layout.selection, layout.slots[3].id)
    }

    func testLateChangesDoNotReachOtherBands() {
        var layout = EqualizerLayout(EqualizerPreset.flat.bands)
        let gone = layout.slots[1].id
        layout.remove(gone)
        let before = layout
        layout.change(gone) { $0.gain = 9 }
        layout.select(gone)
        XCTAssertEqual(layout, before)
    }

    func testReplacingKeepsNumbersAndLimit() {
        var layout = EqualizerLayout(EqualizerPreset.flat.bands)
        let ids = layout.slots.map(\.id)
        layout.select(ids[4])
        layout.replace(with: Array(EqualizerPreset.builtIn[1].bands.prefix(3)))
        XCTAssertEqual(layout.slots.map(\.id), Array(ids.prefix(3)))
        XCTAssertEqual(layout.selection, ids[2])
        layout.replace(with: (0..<30).map { EqualizerBand(frequency: 100 + Double($0)) })
        XCTAssertEqual(layout.slots.count, Equalizer.maximumBands)
        layout.add()
        XCTAssertEqual(layout.slots.count, Equalizer.maximumBands)
    }

    func testAnyOrderOfEditsKeepsAPickedBand() {
        var random = SystemRandomNumberGenerator(), layout = EqualizerLayout(), seen: [Int] = [0]
        for _ in 0..<20_000 {
            let id = seen.randomElement(using: &random) ?? 0
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1: layout.add()
            case 2, 3: layout.remove(Bool.random(using: &random) ? id : layout.selection ?? id)
            case 4: layout.change(id) { $0.gain = .random(in: -30...30, using: &random) }
            default:
                layout.select(id)
                if Int.random(in: 0..<8, using: &random) == 0 {
                    layout.replace(with: EqualizerPreset.builtIn.randomElement(using: &random)?.bands ?? [])
                }
            }
            seen = Array((seen + layout.slots.map(\.id)).suffix(40))
            XCTAssertEqual(layout.selected == nil, layout.slots.isEmpty)
            XCTAssertLessThanOrEqual(layout.slots.count, Equalizer.maximumBands)
            XCTAssertEqual(Set(layout.slots.map(\.id)).count, layout.slots.count)
        }
    }
}
