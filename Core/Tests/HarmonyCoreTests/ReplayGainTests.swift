import XCTest
@testable import HarmonyCore

final class ReplayGainTests: XCTestCase {
    private func gain(_ tags: [String: String]) -> ReplayGain {
        ReplayGain(TrackMetadata(tags: tags.mapValues { [$0] }))
    }

    func testReadsTheWaysTaggersWriteGains() {
        let full = gain([
            "REPLAYGAIN_TRACK_GAIN": "-7.43 dB", "replaygain_album_gain": "+1,5 dB", "REPLAYGAIN_TRACK_PEAK": "0.988",
            "REPLAYGAIN_ALBUM_PEAK": "1.02",
        ])
        XCTAssertEqual(full, ReplayGain(song: -7.43, album: 1.5, songPeak: 0.988, albumPeak: 1.02))
        XCTAssertEqual(gain(["REPLAYGAIN_TRACK_GAIN": "-3.2dB"]).song, -3.2)
        for bad in ["", "loud", "nan", "inf", "-900 dB"] {
            XCTAssertTrue(gain(["REPLAYGAIN_TRACK_GAIN": bad]).isEmpty, bad)
        }
        XCTAssertEqual(ReplayGain.tag(named: "itlk/com.apple.iTunes.replaygain_track_gain"), "REPLAYGAIN_TRACK_GAIN")
        XCTAssertNil(ReplayGain.tag(named: "itlk/com.apple.iTunes.iTunNORM"))
    }

    func testScaleFollowsTheModeAndFallsBack() {
        let both = ReplayGain(song: -6, album: -12)
        XCTAssertEqual(both.scale(for: .off), 1)
        XCTAssertEqual(both.scale(for: .song), 0.501, accuracy: 0.001)
        XCTAssertEqual(both.scale(for: .album), 0.251, accuracy: 0.001)
        XCTAssertEqual(ReplayGain(song: -6).scale(for: .album), 0.501, accuracy: 0.001)
        XCTAssertEqual(ReplayGain(album: -12).scale(for: .song), 0.251, accuracy: 0.001)
        XCTAssertEqual(ReplayGain().scale(for: .song), 1)
    }

    func testRaisingASongStopsAtItsPeak() {
        XCTAssertEqual(ReplayGain(song: 6, songPeak: 0.8).scale(for: .song), 1.25, accuracy: 0.001)
        XCTAssertEqual(ReplayGain(song: 6, songPeak: 1.1).scale(for: .song), 1)
        XCTAssertEqual(ReplayGain(song: 6).scale(for: .song), 1.995, accuracy: 0.001)
        // Peaks don't matter when turning a song down.
        XCTAssertEqual(ReplayGain(song: -6, songPeak: 1.4).scale(for: .song), 0.501, accuracy: 0.001)
    }
}
