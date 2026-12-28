import AVFoundation
import Accelerate
import os

/// Measures the playing audio in five frequency bands, from bass to treble, for the visualizer.
/// Audio arrives on Core Audio's thread from a tap on the engine's output; views read the latest levels.
/// The analysis has a lock of its own, so views never wait for it: they only share the finished levels.
final class AudioLevelMeter: @unchecked Sendable {
    static let bands = 5
    static let spectrumBands = 56
    private static let size = 1024
    /// FFT bins at the edges of each band, spaced evenly in pitch (about 90 Hz to 10 kHz at 44.1 kHz).
    private static let edges = [2, 5, 12, 30, 80, 232]

    private struct Work {
        /// A slowly falling peak per band, so quiet and loud songs both fill the bars.
        var peaks = [Float](repeating: 1e-6, count: AudioLevelMeter.bands)
        var samples = [Float](repeating: 0, count: AudioLevelMeter.size)
        var filled = 0
    }
    private let work = OSAllocatedUnfairLock(initialState: Work())
    private let shown = SharedLevels(count: bands)
    private let spectrumMeter = SpectrumMeter()
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(
        ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)

    /// The latest level of each band, from 0 to 1. Audio is only analysed while something reads them.
    var levels: [Float] { shown.read() }

    /// The latest level of each pitch from low to high, from 0 to 1, for the equalizer's graph. Like `levels`,
    /// they're only worked out while something reads them.
    var spectrum: [Float] { spectrumMeter.levels }

    /// Lets the bars fall back to rest, for example after the audio is replaced.
    func reset() {
        shown.reset()
        spectrumMeter.reset()
    }

    /// Analyses audio from the engine's output.
    func consume(_ buffer: AVAudioPCMBuffer) {
        consume(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: Int(buffer.frameLength))
        spectrumMeter.consume(buffer)
    }

    /// Mixes the channels to mono and analyses each full block of samples. The player hands the
    /// tap 32-bit float channels, one buffer per channel.
    private func consume(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let channels = buffers.compactMap { buffer -> UnsafeBufferPointer<Float>? in
            guard let data = buffer.mData else { return nil }
            let count = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            return UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
        }
        guard let first = channels.first, !first.isEmpty else { return }
        let isShown = shown.isRead
        let levels = work.withLockUnchecked { state -> [Float]? in
            // Nothing shows the bars, as when the screen is locked.
            guard isShown else {
                state.filled = 0
                return nil
            }
            var levels: [Float]?
            for frame in 0..<first.count {
                var sum: Float = 0
                for channel in channels where frame < channel.count { sum += channel[frame] }
                state.samples[state.filled] = sum / Float(channels.count)
                state.filled += 1
                if state.filled == Self.size {
                    levels = analyse(&state)
                    state.filled = 0
                }
            }
            return levels
        }
        if let levels { shown.publish(levels) }
    }

    private func analyse(_ state: inout Work) -> [Float]? {
        guard let fft else { return nil }
        let windowed = vDSP.multiply(state.samples, window)
        var real = [Float](repeating: 0, count: Self.size / 2)
        var imaginary = [Float](repeating: 0, count: Self.size / 2)
        var power = [Float](repeating: 0, count: Self.size / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        return (0..<Self.bands).map { band in
            let range = Self.edges[band]..<Self.edges[band + 1]
            let energy = power[range].reduce(0, +) / Float(range.count)
            // Loudness is heard on a log scale, so compare in decibels against the band's recent peak.
            let decibels = 10 * log10(max(energy, 1e-12))
            // The peak falls about 15 dB a second, so a band that goes quiet still moves soon after.
            state.peaks[band] = max(decibels, state.peaks[band] - 0.35)
            // An 18 dB window with a curve keeps quiet moments low and lets beats reach the top.
            let level = max(0, min(1, 1 - (state.peaks[band] - decibels) / 18))
            // The view eases between readings, so the raw level is kept here.
            return pow(level, 1.6)
        }
    }
}

/// The latest levels, passed from the audio's thread to the main thread.
private final class SharedLevels: Sendable {
    private struct State {
        var levels: [Float]
        /// When the levels were last read, in nanoseconds since the device started.
        var lastRead: UInt64 = 0
    }
    private let state: OSAllocatedUnfairLock<State>
    private let count: Int

    init(count: Int) {
        self.count = count
        state = OSAllocatedUnfairLock(initialState: State(levels: [Float](repeating: 0, count: count)))
    }

    /// Whether something read the levels in the last second.
    var isRead: Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        return state.withLock { now < $0.lastRead + 1_000_000_000 }
    }

    func read() -> [Float] {
        let now = DispatchTime.now().uptimeNanoseconds
        return state.withLock {
            $0.lastRead = now
            return $0.levels
        }
    }

    func publish(_ levels: [Float]) { state.withLock { $0.levels = levels } }
    func reset() { publish([Float](repeating: 0, count: count)) }
}

/// Measures the playing audio finely enough to draw its spectrum. Bass needs a longer stretch of audio than the
/// visualizer's bars do, so it looks at the last 4096 samples, about a tenth of a second, every 1024.
private final class SpectrumMeter: @unchecked Sendable {
    private static let size = 4096
    private static let hop = 1024

    private struct Work {
        /// The loudest pitch lately, falling slowly, so quiet songs fill the graph too.
        var peak: Float = -20
        var samples = [Float](repeating: 0, count: SpectrumMeter.size)
        var fresh = 0
    }
    private let work = OSAllocatedUnfairLock(initialState: Work())
    private let shown = SharedLevels(count: AudioLevelMeter.spectrumBands)
    private let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(
        ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)

    var levels: [Float] { shown.read() }
    func reset() { shown.reset() }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0, shown.isRead else { return }
        let frames = Int(buffer.frameLength), count = Int(buffer.format.channelCount)
        let rate = Float(buffer.format.sampleRate)
        let levels = work.withLockUnchecked { state -> [Float]? in
            var mono = [Float](repeating: 0, count: frames)
            for channel in 0..<count {
                vDSP.add(mono, UnsafeBufferPointer(start: channels[channel], count: frames), result: &mono)
            }
            vDSP.divide(mono, Float(count), result: &mono)
            state.samples.append(contentsOf: mono)
            state.samples.removeFirst(state.samples.count - Self.size)
            state.fresh += frames
            guard state.fresh >= Self.hop else { return nil }
            state.fresh = 0
            return analyse(&state, rate: rate)
        }
        if let levels { shown.publish(levels) }
    }

    private func analyse(_ state: inout Work, rate: Float) -> [Float]? {
        guard let fft else { return nil }
        let half = Self.size / 2, windowed = vDSP.multiply(state.samples, window)
        var real = [Float](repeating: 0, count: half), imaginary = real, power = real
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        let bands = AudioLevelMeter.spectrumBands, bin = rate / Float(Self.size), full = Float(half * half)
        let decibels = (0..<bands).map { band -> Float in
            // The bands are spaced evenly in pitch from 20 Hz to 20 kHz, as on the graph.
            let low = 20 * pow(1000, Float(band) / Float(bands)) / bin
            let high = 20 * pow(1000, Float(band + 1) / Float(bands)) / bin
            let first = Int(low.rounded(.up)), last = min(Int(high), half - 1)
            var energy: Float = 0
            if first <= last {
                for index in first...last { energy = max(energy, power[index]) }
            } else {
                // In the bass a band is narrower than what the measurement can tell apart.
                let middle = min((low + high) / 2, Float(half - 2)), index = Int(middle), share = middle - Float(index)
                energy = power[index] * (1 - share) + power[index + 1] * share
            }
            // Music gets quieter toward the treble, so that's evened out to show all of it.
            return 10 * log10(max(energy / full, 1e-12)) + 3.5 * log2((low + high) / 2 * bin / 1000)
        }
        state.peak = max(decibels.max() ?? -90, state.peak - 0.1, -60)
        return decibels.map { max(0, min(1, 1 + ($0 - state.peak) / 42)) }
    }
}
