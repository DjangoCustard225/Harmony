import XCTest
@testable import HarmonyCore

final class LoudnessTests: XCTestCase {
    private func measure(
        _ parts: [(amplitude: Double, seconds: Double)], frequency: Double = 997, rate: Double = 48000,
        channels: Int = 2
    ) -> Loudness? {
        var meter = LoudnessMeter(sampleRate: rate, channels: channels)
        for part in parts {
            let samples = (0..<Int(part.seconds * rate)).map {
                Float(part.amplitude * sin(2 * .pi * frequency * Double($0) / rate))
            }
            // Odd sizes, since files aren't read in whole blocks.
            for start in stride(from: 0, to: samples.count, by: 4099) {
                samples[start..<min(start + 4099, samples.count)].withUnsafeBufferPointer { buffer in
                    meter.add(Array(repeating: buffer.baseAddress!, count: channels), count: buffer.count)
                }
            }
        }
        return meter.result
    }

    /// EBU Tech 3341: a 1 kHz sine at -23 dBFS in both channels measures -23 LUFS.
    func testReferenceTonesMeasureTheirLevel() throws {
        for (level, rate) in [(-23.0, 48000.0), (-33, 48000), (-23, 44100), (-23, 96000)] {
            let tone = try XCTUnwrap(measure([(pow(10, level / 20), 5)], rate: rate))
            XCTAssertEqual(tone.level, level, accuracy: 0.1, "\(rate)")
            XCTAssertEqual(tone.peak, pow(10, level / 20), accuracy: 0.001)
            XCTAssertEqual(tone.seconds, 5, accuracy: 0.001)
        }
        // A single channel plays from both speakers, as loud as the same sound in two.
        XCTAssertEqual(
            try XCTUnwrap(measure([(0.1, 5)], channels: 1)).level, measure([(0.1, 5)])!.level, accuracy: 0.01)
    }

    func testQuietPassagesAreLeftOut() throws {
        let loud = pow(10, -23.0 / 20), quiet = pow(10, -36.0 / 20)
        let song = try XCTUnwrap(measure([(quiet, 10), (loud, 60), (quiet, 10), (0, 10)]))
        XCTAssertEqual(song.level, -23, accuracy: 0.1)
        XCTAssertNil(measure([(0, 5)]))
        XCTAssertNil(measure([(0.5, 0.3)]))
    }

    func testMeasuredSongsGetGainsLikeTags() {
        let loud = Loudness(level: -8, peak: 1, seconds: 200), quiet = Loudness(level: -20, peak: 0.5, seconds: 200)
        XCTAssertEqual(ReplayGain(measured: loud), ReplayGain(song: -10, songPeak: 1))
        XCTAssertEqual(ReplayGain(measured: quiet).scale(for: .song), Float(pow(10, 2.0 / 20)), accuracy: 0.001)
        // On an album both change alike, so the quiet song stays quieter.
        let first = ReplayGain(measured: loud, album: [loud, quiet])
        let second = ReplayGain(measured: quiet, album: [loud, quiet])
        XCTAssertEqual(first.album ?? 0, -7.26, accuracy: 0.01)
        XCTAssertEqual(first.album, second.album)
        XCTAssertEqual(second.albumPeak, 1)
    }
}
