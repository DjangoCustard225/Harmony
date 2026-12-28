import Foundation

/// Runs the equalizer's bands over audio as it plays. A change is worked out beside the old sound and then blended
/// in, over a few hundredths of a second, so it's never heard as a click. Moving the filters themselves would do
/// most of a low band's change in one step. Used by one thread at a time; `process` neither allocates nor waits.
public final class EqualizerFilter {
    /// What to play: a filter per band, then a volume.
    public struct Setting: Sendable {
        fileprivate let filters: [BiquadCoefficients]
        fileprivate let volume: Double

        /// Leaves the sound exactly as it is.
        public static let off = Setting(filters: [], volume: 1)

        private init(filters: [BiquadCoefficients], volume: Double) {
            self.filters = filters
            self.volume = volume
        }

        public init(_ bands: [EqualizerBand], rate: Double) {
            let bands = bands.prefix(Equalizer.maximumBands)
            filters = bands.map { BiquadCoefficients($0, rate: rate) }
            volume = pow(10, Equalizer.headroom(for: Array(bands), rate: rate) / 20)
        }
    }

    /// The bands' filters, with what each remembers of the last two samples of the left and right channels.
    private struct Chain {
        private struct Stage {
            var filter = BiquadCoefficients.identity
            var left = (0.0, 0.0), right = (0.0, 0.0)
        }
        private let stages = UnsafeMutableBufferPointer<Stage>.allocate(capacity: Equalizer.maximumBands)
        private var volume: Float = 1
        /// Whether audio passes through untouched.
        private(set) var isIdle = true

        init() { stages.initialize(repeating: Stage()) }

        func free() {
            stages.deinitialize()
            stages.deallocate()
        }

        /// Takes on a setting, forgetting earlier audio.
        mutating func start(_ setting: Setting) {
            for index in stages.indices {
                stages[index] = Stage(filter: index < setting.filters.count ? setting.filters[index] : .identity)
            }
            volume = Float(setting.volume)
            isIdle = volume == 1 && stages.allSatisfy { $0.filter == .identity }
        }

        func run(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, _ frames: Int) {
            guard !isIdle else { return }
            for index in stages.indices where stages[index].filter != .identity {
                Self.run(stages[index].filter, &stages[index].left, left, frames)
                if let right { Self.run(stages[index].filter, &stages[index].right, right, frames) }
            }
            guard volume != 1 else { return }
            for frame in 0..<frames {
                left[frame] *= volume
                right?[frame] *= volume
            }
        }

        private static func run(
            _ filter: BiquadCoefficients, _ memory: inout (Double, Double), _ samples: UnsafeMutablePointer<Float>,
            _ frames: Int
        ) {
            var (z1, z2) = memory
            for frame in 0..<frames {
                let input = Double(samples[frame])
                let output = filter.b0 * input + z1
                z1 = filter.b1 * input - filter.a1 * output + z2
                z2 = filter.b2 * input - filter.a2 * output
                samples[frame] = Float(output)
            }
            // After silence, what's left would shrink into numbers too small to compute quickly.
            memory = (abs(z1) < 1e-20 ? 0 : z1, abs(z2) < 1e-20 ? 0 : z2)
        }
    }

    private static let block = 256
    /// Frames the new filters run unheard, to settle, and then those over which they're blended in.
    private static let settling = 1024
    private static let blending = 2048

    private var heard = Chain()
    private var next = Chain()
    /// Frames since the change began; nil when there's none.
    private var progress: Int?
    /// The latest setting asked for during a change, which comes after it. Ready to run, so that nothing has to be
    /// freed later on the audio thread.
    private var waiting = Chain()
    private var isWaiting = false
    private let spare = UnsafeMutablePointer<Float>.allocate(capacity: 2 * block)
    /// What peaks are turned down by right now.
    private var limit: Float = 1

    public init() {}

    deinit {
        heard.free()
        next.free()
        waiting.free()
        spare.deallocate()
    }

    /// Whether audio passes through untouched.
    public var isIdle: Bool { progress == nil && heard.isIdle }

    /// Blends into `setting`, or takes it on at once when the audio before has nothing to do with what follows.
    public func apply(_ setting: Setting, gliding: Bool = true) {
        if !gliding {
            heard.start(setting)
            progress = nil
            isWaiting = false
        } else if progress != nil {
            waiting.start(setting)
            isWaiting = true
        } else {
            next.start(setting)
            begin()
        }
    }

    private func begin() { progress = heard.isIdle && next.isIdle ? nil : 0 }

    /// Filters `frames` samples in place. `right` is nil for mono.
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, frames: Int) {
        guard !isIdle || limit < 1 else { return }
        filter(left, right, frames)
        holdPeaks(left, right, frames)
    }

    /// Keeps peaks from going past full scale, where they'd be cut off. The volume already makes up for boosts, but
    /// a filter also shifts pitches against each other, so peaks can grow even when it only cuts. A peak is turned
    /// down at once and let go slowly, over about a tenth of a second; anything quieter passes through as it is.
    private func holdPeaks(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, _ frames: Int) {
        var limit = limit
        for frame in 0..<frames {
            let peak = max(abs(left[frame]), right.map { abs($0[frame]) } ?? 0)
            if peak * limit > 1 { limit = 1 / peak }
            guard limit < 1 else { continue }
            left[frame] = min(max(left[frame] * limit, -1), 1)
            if let right { right[frame] = min(max(right[frame] * limit, -1), 1) }
            limit += (1 - limit) * 0.0002
            // The rest can't be heard, and gets too small to add up.
            if limit > 0.999 { limit = 1 }
        }
        self.limit = limit
    }

    private func filter(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, _ frames: Int) {
        var start = 0
        while start < frames {
            guard let progress else { return heard.run(left + start, right.map { $0 + start }, frames - start) }
            let count = min(Self.block, frames - start)
            blend(left + start, right.map { $0 + start }, count, from: progress)
            start += count
            if progress + count < Self.settling + Self.blending {
                self.progress = progress + count
            } else {
                swap(&heard, &next)
                self.progress = nil
                if isWaiting {
                    swap(&next, &waiting)
                    isWaiting = false
                    begin()
                }
            }
        }
    }

    private func blend(
        _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, _ frames: Int, from progress: Int
    ) {
        let newLeft = spare, newRight = right == nil ? nil : spare + Self.block
        newLeft.update(from: left, count: frames)
        if let right { newRight?.update(from: right, count: frames) }
        heard.run(left, right, frames)
        next.run(newLeft, newRight, frames)
        for frame in 0..<frames {
            let time = min(max(Float(progress + frame - Self.settling) / Float(Self.blending), 0), 1)
            // Starts and ends gently.
            let share = time * time * (3 - 2 * time)
            left[frame] += (newLeft[frame] - left[frame]) * share
            if let right, let newRight { right[frame] += (newRight[frame] - right[frame]) * share }
        }
    }
}
