import Foundation

/// How loud a song sounds, measured from its audio.
public struct Loudness: Codable, Equatable, Sendable {
    /// Integrated loudness in LUFS, as ITU-R BS.1770 defines it.
    public var level: Double
    /// The loudest sample, where 1 is full scale.
    public var peak: Double
    /// How much audio was measured, to weigh songs against each other.
    public var seconds: Double

    public init(level: Double, peak: Double, seconds: Double) {
        self.level = level
        self.peak = peak
        self.seconds = seconds
    }
}

extension ReplayGain {
    /// What ReplayGain 2 tags would say about a measured song. `album` holds every song on its album,
    /// or is empty when they aren't all measured.
    public init(measured song: Loudness, album: [Loudness] = []) {
        func gain(_ level: Double) -> Double { max(-40, min(20, -18 - level)) }
        self.init(song: gain(song.level), songPeak: song.peak)
        let seconds = album.reduce(0) { $0 + $1.seconds }
        guard seconds > 0 else { return }
        let power = album.reduce(0) { $0 + $1.seconds * pow(10, $1.level / 10) } / seconds
        self.album = gain(10 * log10(power))
        albumPeak = album.map(\.peak).max()
    }
}

/// Measures loudness as ITU-R BS.1770-4 does: samples are weighted by how well they're heard, then averaged
/// over overlapping blocks of 400 ms, leaving out silence and passages much quieter than the rest.
public struct LoudnessMeter {
    /// Two second-order filters in a row: the head's effect on treble, then a cut below the audible bass.
    private struct Weighting {
        struct Stage {
            var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
            var z1 = 0.0, z2 = 0.0

            @inline(__always) mutating func filter(_ x: Double) -> Double {
                let y = b0 * x + z1
                z1 = b1 * x - a1 * y + z2
                z2 = b2 * x - a2 * y
                return y
            }
        }
        var shelf = Stage(), highPass = Stage()

        init(rate: Double) {
            var k = tan(.pi * 1681.974450955533 / rate), q = 0.7071752369554196
            let high = pow(10, 3.999843853973347 / 20), band = pow(high, 0.4996667741545416)
            var a0 = 1 + k / q + k * k
            shelf.b0 = (high + band * k / q + k * k) / a0
            shelf.b1 = 2 * (k * k - high) / a0
            shelf.b2 = (high - band * k / q + k * k) / a0
            shelf.a1 = 2 * (k * k - 1) / a0
            shelf.a2 = (1 - k / q + k * k) / a0
            k = tan(.pi * 38.13547087602444 / rate)
            q = 0.5003270373238773
            a0 = 1 + k / q + k * k
            highPass.b1 = -2
            highPass.b2 = 1
            highPass.a1 = 2 * (k * k - 1) / a0
            highPass.a2 = (1 - k / q + k * k) / a0
        }

        mutating func reset() {
            shelf.z1 = 0
            shelf.z2 = 0
            highPass.z1 = 0
            highPass.z2 = 0
        }
    }

    private let rate: Double
    private let weights: [Double]
    private var filters: [Weighting]
    /// Frames in 100 ms, the distance between blocks.
    private let step: Int
    private var filled = 0
    private var power = 0.0
    /// The last steps' power; four make a block.
    private var steps: [Double] = []
    private var blocks: [Double] = []
    private var peak: Float = 0
    private var frames = 0

    public init(sampleRate: Double, channels: Int) {
        rate = sampleRate
        step = max(1, Int((sampleRate / 10).rounded()))
        filters = Array(repeating: Weighting(rate: sampleRate), count: channels)
        weights = (0..<channels).map { channel in
            switch channels {
            // One channel comes out of both speakers.
            case 1: 2
            // Surround sound leaves out the subwoofer and counts the speakers behind for more.
            case 6...: channel == 3 ? 0 : channel > 3 ? 1.41 : 1
            default: 1
            }
        }
    }

    /// Adds the next samples, one buffer of `count` for each channel.
    public mutating func add(_ samples: [UnsafePointer<Float>], count: Int) {
        var start = 0
        while start < count {
            let end = min(count, start + step - filled)
            for channel in samples.indices where channel < filters.count {
                let source = samples[channel], weight = weights[channel]
                // Kept in local variables, which the loop needs to run at full speed.
                var filter = filters[channel], sum = 0.0, highest = peak
                for index in start..<end {
                    let sample = source[index]
                    highest = max(highest, abs(sample))
                    let heard = filter.highPass.filter(filter.shelf.filter(Double(sample)))
                    sum += heard * heard
                }
                filters[channel] = filter
                peak = highest
                power += sum * weight
            }
            filled += end - start
            start = end
            if filled == step { finishStep() }
        }
        frames += count
    }

    private mutating func finishStep() {
        steps.append(power / Double(step))
        power = 0
        filled = 0
        guard steps.count == 4 else { return }
        blocks.append(steps.reduce(0, +) / 4)
        steps.removeFirst()
    }

    /// Continues with audio from elsewhere in the song, which doesn't follow on from the last.
    public mutating func skip() {
        for index in filters.indices { filters[index].reset() }
        steps = []
        power = 0
        filled = 0
    }

    /// The loudness so far; nil for silence, or less than a block.
    public var result: Loudness? {
        func average(above level: Double) -> Double? {
            let limit = pow(10, (level + 0.691) / 10), loud = blocks.filter { $0 > limit }
            return loud.isEmpty ? nil : -0.691 + 10 * log10(loud.reduce(0, +) / Double(loud.count))
        }
        guard let rough = average(above: -70), let level = average(above: max(-70, rough - 10)), level.isFinite else {
            return nil
        }
        return Loudness(level: level, peak: Double(peak), seconds: Double(frames) / rate)
    }
}
