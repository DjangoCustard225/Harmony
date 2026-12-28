import Foundation

/// One filter of the equalizer.
public struct EqualizerBand: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case bell, lowShelf, highShelf, lowCut, highCut

        /// Cuts only have a frequency and a width.
        public var hasGain: Bool { self != .lowCut && self != .highCut }
    }

    public static let frequencies: ClosedRange<Double> = 20...20_000
    public static let gains: ClosedRange<Double> = -24...24
    public static let qs: ClosedRange<Double> = 0.1...10

    public var kind: Kind
    /// In hertz.
    public var frequency: Double { didSet { frequency = Self.fit(frequency, Self.frequencies, or: 1000) } }
    /// In decibels.
    public var gain: Double { didSet { gain = Self.fit(gain, Self.gains, or: 0) } }
    /// How narrow the band is.
    public var q: Double { didSet { q = Self.fit(q, Self.qs, or: Self.defaultQ) } }

    public static let defaultQ = 0.7

    public init(_ kind: Kind = .bell, frequency: Double, gain: Double = 0, q: Double = defaultQ) {
        self.kind = kind
        self.frequency = Self.fit(frequency, Self.frequencies, or: 1000)
        self.gain = Self.fit(gain, Self.gains, or: 0)
        self.q = Self.fit(q, Self.qs, or: Self.defaultQ)
    }

    private static func fit(_ value: Double, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }
}

/// A named set of bands.
public struct EqualizerPreset: Codable, Hashable, Sendable {
    public var name: String
    public var bands: [EqualizerBand]

    public init(name: String, bands: [EqualizerBand]) {
        self.name = name
        self.bands = bands
    }

    /// The ones that come with the app. They share a layout, so each can be picked and then adjusted.
    public static let builtIn: [EqualizerPreset] = [
        .init("Flat", 0, 0, 0, 0, 0), .init("Bass Boost", 6, 2, 0, 0, 0), .init("Less Bass", -6, -2, 0, 0, 0),
        .init("Loudness", 5, 0, -1.5, 1, 4), .init("Treble Boost", 0, 0, 0, 2, 5), .init("Vocals", -3, -1.5, 2, 3, 0),
    ]
    public static let flat = builtIn[0]

    private init(_ name: String, _ low: Double, _ lowMid: Double, _ mid: Double, _ highMid: Double, _ high: Double) {
        self.init(
            name: name,
            bands: [
                .init(.lowShelf, frequency: 80, gain: low), .init(frequency: 250, gain: lowMid),
                .init(frequency: 1000, gain: mid), .init(frequency: 3500, gain: highMid),
                .init(.highShelf, frequency: 10_000, gain: high),
            ])
    }
}

/// What a set of bands does to the sound.
public enum Equalizer {
    public static let maximumBands = 10

    /// The change in decibels at `frequency`.
    public static func response(of bands: [EqualizerBand], at frequency: Double, rate: Double = 48_000) -> Double {
        bands.reduce(0) { $0 + BiquadCoefficients($1, rate: rate).decibels(at: frequency, rate: rate) }
    }

    /// The change in decibels at each of `frequencies`, for drawing a curve.
    public static func response(
        of bands: [EqualizerBand], at frequencies: [Double], rate: Double = 48_000
    ) -> [Double] {
        let filters = bands.map { BiquadCoefficients($0, rate: rate) }
        return frequencies.map { frequency in
            filters.reduce(0) { $0 + $1.decibels(at: frequency, rate: rate) }
        }
    }

    /// How far to turn the sound down, in decibels, so what the bands raise can't distort. Zero or less.
    public static func headroom(for bands: [EqualizerBand], rate: Double = 48_000) -> Double {
        let filters = bands.map { BiquadCoefficients($0, rate: rate) }
        let steps = 240, top = min(EqualizerBand.frequencies.upperBound, rate * 0.49)
        let even = (0...steps).map { 20 * pow(top / 20, Double($0) / Double(steps)) }
        let peak = (even + bands.map { min($0.frequency, top) }).reduce(0.0) { peak, frequency in
            max(peak, filters.reduce(0) { $0 + $1.decibels(at: frequency, rate: rate) })
        }
        return peak > 0.01 ? -peak : 0
    }

    /// A new band in the middle of the widest gap between the others, leaving out the far ends of hearing.
    public static func newBand(among bands: [EqualizerBand]) -> EqualizerBand {
        let edges = ([40, 16_000] + bands.map(\.frequency)).sorted()
        let gap = zip(edges, edges.dropFirst()).max { $0.1 / $0.0 < $1.1 / $1.0 } ?? (40, 16_000)
        return EqualizerBand(frequency: (gap.0 * gap.1).squareRoot().rounded(), q: 1)
    }
}

/// A filter of two poles and two zeros, from Robert Bristow-Johnson's Audio EQ Cookbook, which AutoEq also uses.
public struct BiquadCoefficients: Equatable, Sendable {
    public var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    /// Changes nothing.
    public static let identity = BiquadCoefficients()

    private init() {}

    public init(_ band: EqualizerBand, rate: Double) {
        guard !band.kind.hasGain || band.gain != 0, rate > 0 else { return }
        let turn = 2 * Double.pi * min(band.frequency, rate * 0.49) / rate
        let cosine = cos(turn), alpha = sin(turn) / (2 * band.q)
        let a = pow(10, band.gain / 40), slope = 2 * a.squareRoot() * alpha
        let a0: Double
        switch band.kind {
        case .bell:
            a0 = 1 + alpha / a
            b0 = 1 + alpha * a
            b1 = -2 * cosine
            b2 = 1 - alpha * a
            a1 = -2 * cosine
            a2 = 1 - alpha / a
        case .lowShelf:
            a0 = (a + 1) + (a - 1) * cosine + slope
            b0 = a * ((a + 1) - (a - 1) * cosine + slope)
            b1 = 2 * a * ((a - 1) - (a + 1) * cosine)
            b2 = a * ((a + 1) - (a - 1) * cosine - slope)
            a1 = -2 * ((a - 1) + (a + 1) * cosine)
            a2 = (a + 1) + (a - 1) * cosine - slope
        case .highShelf:
            a0 = (a + 1) - (a - 1) * cosine + slope
            b0 = a * ((a + 1) + (a - 1) * cosine + slope)
            b1 = -2 * a * ((a - 1) + (a + 1) * cosine)
            b2 = a * ((a + 1) + (a - 1) * cosine - slope)
            a1 = 2 * ((a - 1) - (a + 1) * cosine)
            a2 = (a + 1) - (a - 1) * cosine - slope
        case .lowCut:
            a0 = 1 + alpha
            b0 = (1 + cosine) / 2
            b1 = -(1 + cosine)
            b2 = (1 + cosine) / 2
            a1 = -2 * cosine
            a2 = 1 - alpha
        case .highCut:
            a0 = 1 + alpha
            b0 = (1 - cosine) / 2
            b1 = 1 - cosine
            b2 = (1 - cosine) / 2
            a1 = -2 * cosine
            a2 = 1 - alpha
        }
        b0 /= a0
        b1 /= a0
        b2 /= a0
        a1 /= a0
        a2 /= a0
    }

    /// The change in decibels at `frequency`.
    public func decibels(at frequency: Double, rate: Double) -> Double {
        let turn = 2 * Double.pi * min(frequency, rate / 2) / rate
        let c1 = cos(turn), s1 = sin(turn), c2 = cos(2 * turn), s2 = sin(2 * turn)
        func power(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let real = x0 + x1 * c1 + x2 * c2, imaginary = x1 * s1 + x2 * s2
            return real * real + imaginary * imaginary
        }
        return 10 * log10(max(power(b0, b1, b2), 1e-12) / max(power(1, a1, a2), 1e-12))
    }
}
