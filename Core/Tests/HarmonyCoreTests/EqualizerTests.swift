import XCTest
@testable import HarmonyCore

final class EqualizerTests: XCTestCase {
    private let bands: [EqualizerBand] = [
        .init(.lowShelf, frequency: 105, gain: 6), .init(frequency: 1000, gain: -5, q: 1.4),
        .init(frequency: 3200, gain: 4, q: 3), .init(.highShelf, frequency: 9000, gain: -3),
        .init(.lowCut, frequency: 25), .init(.highCut, frequency: 18_000),
    ]

    /// Plays a tone through the filter and measures how much louder it comes out, in decibels.
    private func measured(_ setting: EqualizerFilter.Setting, at frequency: Double, rate: Double) -> Double {
        let filter = EqualizerFilter()
        filter.apply(setting, gliding: false)
        let input = (0..<Int(rate)).map { Float(0.25 * sin(2 * .pi * frequency * Double($0) / rate)) }
        var output = input
        output.withUnsafeMutableBufferPointer { samples in
            for start in stride(from: 0, to: samples.count, by: 512) {
                filter.process(samples.baseAddress! + start, nil, frames: min(512, samples.count - start))
            }
        }
        // Once it has settled.
        func power(_ samples: [Float]) -> Double { samples.suffix(Int(rate) / 2).reduce(0) { $0 + Double($1 * $1) } }
        return 10 * log10(power(output) / power(input))
    }

    func testSoundMatchesCurve() {
        for rate in [44_100.0, 48_000, 96_000] {
            let setting = EqualizerFilter.Setting(bands, rate: rate),
                headroom = Equalizer.headroom(for: bands, rate: rate)
            for frequency in [40.0, 100, 440, 1000, 3200, 8000, 15_000] {
                XCTAssertEqual(
                    measured(setting, at: frequency, rate: rate),
                    Equalizer.response(of: bands, at: frequency, rate: rate) + headroom, accuracy: 0.05,
                    "\(frequency) Hz at \(rate)")
            }
        }
    }

    func testBandsReachTheirGain() {
        XCTAssertEqual(Equalizer.response(of: [.init(frequency: 1000, gain: 7, q: 2)], at: 1000), 7, accuracy: 0.001)
        let low = [EqualizerBand(.lowShelf, frequency: 200, gain: -8)]
        XCTAssertEqual(Equalizer.response(of: low, at: 5), -8, accuracy: 0.05)
        XCTAssertEqual(Equalizer.response(of: low, at: 200), -4, accuracy: 0.01)
        XCTAssertEqual(Equalizer.response(of: low, at: 15_000), 0, accuracy: 0.05)
        XCTAssertLessThan(Equalizer.response(of: [.init(.lowCut, frequency: 200)], at: 20), -35)
        XCTAssertLessThan(Equalizer.response(of: [.init(.highCut, frequency: 200)], at: 2000), -35)
    }

    func testHeadroomKeepsBoostsFromDistorting() {
        XCTAssertEqual(Equalizer.headroom(for: EqualizerPreset.flat.bands), 0)
        XCTAssertEqual(Equalizer.headroom(for: [.init(frequency: 1000, gain: -9)]), 0)
        XCTAssertEqual(Equalizer.headroom(for: [.init(frequency: 1234, gain: 6, q: 10)]), -6, accuracy: 0.001)
        // Two boosts in one place add up.
        XCTAssertEqual(
            Equalizer.headroom(for: [.init(frequency: 1000, gain: 6), .init(frequency: 1000, gain: 6)]), -12,
            accuracy: 0.01)
    }

    func testPeaksStayBelowFullScale() {
        // Loud bass with its peaks cut flat, as in much modern music: a low cut makes them grow by several decibels.
        let input = (0..<48_000).map { Float(min(max(3 * sin(2 * .pi * 60 * Double($0) / 48_000), -1), 1)) }
        for size in [64, 512, 4096] {
            let filter = EqualizerFilter()
            filter.apply(.init([.init(.lowCut, frequency: 90)], rate: 48_000), gliding: false)
            var output = input
            output.withUnsafeMutableBufferPointer { samples in
                for start in stride(from: 0, to: samples.count, by: size) {
                    filter.process(samples.baseAddress! + start, nil, frames: min(size, samples.count - start))
                }
            }
            XCTAssertLessThanOrEqual(output.map(abs).max()!, 1)
            // Turned down as a whole, not cut off: few samples sit right at the top.
            XCTAssertLessThan(output.suffix(24_000).count { abs($0) > 0.9999 }, 500)
        }
    }

    func testQuietSoundIsNotLimited() {
        let filter = EqualizerFilter()
        filter.apply(.init([.init(frequency: 1000, gain: -6)], rate: 48_000), gliding: false)
        let input = (0..<9600).map { Float(sin(2 * .pi * 100 * Double($0) / 48_000)) * ($0 < 4800 ? 1.5 : 0.5) }
        var output = input
        output.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, nil, frames: 4800) }
        XCTAssertLessThanOrEqual(output.prefix(4800).map(abs).max()!, 1)
        // Off again, it lets go and then leaves the sound alone.
        filter.apply(.off, gliding: false)
        var silence = [Float](repeating: 0.25, count: 96_000)
        silence.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, nil, frames: $0.count) }
        XCTAssertEqual(silence.last, 0.25)
        XCTAssertGreaterThan(silence[0], 0.15)
    }

    func testFlatAndOffLeaveSoundUntouched() {
        let input = (0..<4096).map { _ in Float.random(in: -1...1) }
        for setting in [.off, EqualizerFilter.Setting(EqualizerPreset.flat.bands, rate: 48_000)] {
            let filter = EqualizerFilter()
            filter.apply(setting)
            var output = input
            output.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, nil, frames: $0.count) }
            XCTAssertEqual(output, input)
            XCTAssertTrue(filter.isIdle)
        }
    }

    func testChangesBlendIn() {
        let rate = 48_000.0, filter = EqualizerFilter()
        var samples = (0..<96_000).map { Float(0.5 * sin(2 * .pi * 50 * Double($0) / rate)) }
        func sharpestBend() -> Float {
            zip(zip(samples, samples.dropFirst()), samples.dropFirst(2)).map { abs($0.0 - 2 * $0.1 + $1) }.max()!
        }
        let clean = sharpestBend()
        let settings = [
            EqualizerFilter.Setting([.init(.lowShelf, frequency: 80, gain: 12)], rate: rate), .off,
            EqualizerFilter.Setting([.init(.highCut, frequency: 60), .init(frequency: 50, gain: -24)], rate: rate),
            EqualizerFilter.Setting([.init(.lowCut, frequency: 100)], rate: rate), .off,
        ]
        samples.withUnsafeMutableBufferPointer { samples in
            for (index, start) in stride(from: 0, to: samples.count, by: 480).enumerated() {
                // The third comes while the second is still blending in.
                if let change = [10, 60, 62, 100, 140].firstIndex(of: index) { filter.apply(settings[change]) }
                filter.process(samples.baseAddress! + start, nil, frames: 480)
            }
        }
        // A click would bend the wave far more sharply than the tone itself does.
        XCTAssertLessThan(sharpestBend(), clean * 2)
        XCTAssertTrue(filter.isIdle)
    }

    func testChannelsStayApart() {
        let filter = EqualizerFilter()
        filter.apply(.init([.init(frequency: 1000, gain: -12)], rate: 48_000), gliding: false)
        var left = [Float](repeating: 0, count: 1024), right = left
        left[0] = 1
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { filter.process(l.baseAddress!, $0.baseAddress!, frames: 1024) }
        }
        XCTAssertNotEqual(left[1], 0)
        XCTAssertTrue(right.allSatisfy { $0 == 0 })
    }

    func testBandsStayInRange() {
        var band = EqualizerBand(frequency: .nan, gain: 99, q: 0)
        XCTAssertEqual(band, .init(frequency: 1000, gain: 24, q: 0.1))
        band.frequency = 5
        XCTAssertEqual(band.frequency, 20)
        XCTAssertEqual(Equalizer.newBand(among: EqualizerPreset.flat.bands).frequency, 500, accuracy: 1)
    }

    func testReadsAutoEqFile() throws {
        let text = """
            Preamp: -6.4 dB
            Filter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70
            Filter 2: ON PK Fc 2215 Hz Gain -2.6 dB Q 1.09\r
            Filter 3: OFF PK Fc 500 Hz Gain 3 dB Q 1
            Filter 4: ON HSC Fc 10000 Hz Gain -1,5 dB Q 0.70
            Filter 5: ON HP Fc 30 Hz
            Filter 6: ON None
            """
        XCTAssertEqual(
            try EqualizerFile.bands(from: text),
            [
                .init(.lowShelf, frequency: 105, gain: 6.5), .init(frequency: 2215, gain: -2.6, q: 1.09),
                .init(.highShelf, frequency: 10_000, gain: -1.5), .init(.lowCut, frequency: 30, q: 0.5.squareRoot()),
            ])
        XCTAssertThrowsError(try EqualizerFile.bands(from: "GraphicEQ: 20 -7.9; 21 -7.9"))
        let many = String(repeating: "Filter: ON PK Fc 100 Hz Gain 1 dB Q 1\n", count: 11)
        XCTAssertThrowsError(try EqualizerFile.bands(from: many)) {
            XCTAssertEqual($0 as? EqualizerFile.Problem, .tooManyBands(11))
        }
    }

    func testReadsHeadphoneList() {
        let all = MeasuredHeadphones.all(
            in: """
                # Index
                This is a list of all equalization profiles.

                - [Sony WH-1000XM5](./oratory1990/over-ear/Sony%20WH-1000XM5) by oratory1990
                - [My Sony](./a/b/My%20Sony) by a
                - [Apple AirPods Pro 2 (51dB + ANC)](./crinacle/711%20in-ear/Apple%20AirPods%20Pro%202%20(51dB%20+%20ANC)) by crinacle on 711
                """)
        XCTAssertEqual(all.map(\.name), ["Sony WH-1000XM5", "My Sony", "Apple AirPods Pro 2 (51dB + ANC)"])
        XCTAssertEqual(all[2].source, "crinacle on 711")
        XCTAssertEqual(
            all[2].correction?.absoluteString,
            "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/crinacle/711%20in-ear/"
                + "Apple%20AirPods%20Pro%202%20(51dB%20%2B%20ANC)/Apple%20AirPods%20Pro%202%20(51dB%20%2B%20ANC)%20ParametricEQ.txt"
        )
        XCTAssertEqual(MeasuredHeadphones.matching("wh1000 sony", in: all).map(\.name), ["Sony WH-1000XM5"])
        XCTAssertEqual(MeasuredHeadphones.matching("sony", in: all).map(\.name), ["Sony WH-1000XM5", "My Sony"])
        XCTAssertEqual(MeasuredHeadphones.matching(" ", in: all).count, 3)
    }

    func testCurveMatchesSingleFrequencies() {
        let bands = EqualizerPreset.builtIn[3].bands + [EqualizerBand(.highCut, frequency: 15_000)]
        let frequencies = [20.0, 80, 440, 1000, 9000, 20_000]
        let curve = Equalizer.response(of: bands, at: frequencies)
        XCTAssertEqual(curve.count, frequencies.count)
        for (frequency, gain) in zip(frequencies, curve) {
            XCTAssertEqual(gain, Equalizer.response(of: bands, at: frequency), accuracy: 1e-9)
        }
    }
}
