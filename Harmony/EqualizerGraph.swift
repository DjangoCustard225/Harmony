import HarmonyCore
import SwiftUI

/// The curve the bands add up to, with a handle for each: sideways for its pitch, up and down for its gain.
/// The playing music's spectrum moves behind it.
///
/// A drag changes a band with every frame, so each part is a view of its own that takes plain values: those whose
/// values stay the same aren't touched.
struct EqualizerGraph: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @State private var grip: Grip?
    fileprivate static let corner: CGFloat = 26

    var body: some View {
        let equalizer = store.player.equalizer, layout = equalizer.layout, bands = layout.bands
        let limit = grip?.limit ?? (bands.contains { $0.kind.hasGain && abs($0.gain) > 12 } ? 24 : 12)
        let dragged = grip.flatMap { layout[$0.band] }
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let scale = GraphScale(size: proxy.size, limit: limit)
                ZStack(alignment: .topLeading) {
                    EqualizerSpectrum()
                    EqualizerCurve(bands: bands, scale: scale).equatable()
                    // On the side the finger isn't.
                    GainLabels(scale: scale, isRight: (dragged?.frequency ?? 0) > 632, isShown: grip != nil)
                    // Each draws the band it's given, never one looked up by its place, which may be gone by then.
                    ForEach(Array(layout.slots.enumerated()), id: \.element.id) { index, slot in
                        BandHandle(
                            equalizer: equalizer, slot: slot, number: index + 1,
                            isSelected: slot.id == layout.selection, scale: scale, grip: $grip
                        )
                        .zIndex(slot.id == layout.selection ? 1 : 0).transition(.opacity)
                    }
                    ZStack {
                        if let dragged { BandReadout(band: dragged, scale: scale) }
                    }
                    .animation(.easeOut(duration: 0.15), value: grip == nil).zIndex(2)
                }
                .coordinateSpace(.named("graph"))
            }
            PitchLabels().padding(.top, 4).padding(.bottom, 12)
        }
        .background {
            RoundedRectangle(cornerRadius: Self.corner).fill(theme.surface)
                .strokeBorder(theme.accent.opacity(0.16), lineWidth: 1)
        }
        // A band can be removed while a finger is still on it.
        .onChange(of: grip != nil && dragged == nil) { _, isGone in
            if isGone { withAnimation(.snappy) { grip = nil } }
        }
        .sensoryFeedback(.selection, trigger: grip?.band) { _, new in new != nil }
        // Crossing zero can be felt, so it's easy to find without looking.
        .sensoryFeedback(.impact(weight: .light), trigger: dragged.map { $0.kind.hasGain && $0.gain == 0 }) {
            old, new in
            old == false && new == true
        }
    }
}

/// A finger on a handle.
private struct Grip: Equatable {
    let band: Int
    /// Where the finger came down.
    let start: CGPoint
    /// The gain at the top of the graph, held so that it doesn't change scale under the finger.
    let limit: Double
    /// How far the finger is from the handle's middle, once it has moved enough to mean it.
    var offset: CGSize?
}

private struct EqualizerCurve: View, Equatable {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let bands: [EqualizerBand]
    let scale: GraphScale

    nonisolated static func == (a: Self, b: Self) -> Bool { a.bands == b.bands && a.scale == b.scale }

    var body: some View {
        CurveDrawing(
            curve: ResponseCurve(bands: bands, limit: scale.limit, reach: scale.reach), scale: scale,
            zero: theme.accent.opacity(0.14), glow: colorScheme == .dark ? 0.85 : 0.45
        )
        .clipShape(.rect(topLeadingRadius: EqualizerGraph.corner, topTrailingRadius: EqualizerGraph.corner))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Draws the line, its glow and the area under it in one go, which costs far less than a view for each.
private struct CurveDrawing: View, Animatable {
    var curve: ResponseCurve
    let scale: GraphScale
    let zero: Color
    let glow: Double

    var animatableData: ResponseCurve.Heights {
        get { curve.animatableData }
        set { curve.animatableData = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let area = CGRect(origin: .zero, size: size), line = curve.path(in: area)
            let colors = GraphicsContext.Shading.linearGradient(
                Gradient(colors: EqualizerColors.stops), startPoint: CGPoint(x: scale.x(share: 0), y: 0),
                endPoint: CGPoint(x: scale.x(share: 1), y: 0))
            func fade(_ stops: [Gradient.Stop], in context: inout GraphicsContext) {
                context.blendMode = .destinationIn
                context.fill(
                    Path(area),
                    with: .linearGradient(
                        Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.fill(Path(CGRect(x: 0, y: size.height / 2 - 0.5, width: size.width, height: 1)), with: .color(zero))
            context.drawLayer { layer in
                layer.opacity = 0.4
                layer.drawLayer { layer in
                    layer.fill(curve.filled().path(in: area), with: colors)
                    fade(
                        [
                            .init(color: .black, location: 0), .init(color: .clear, location: 0.5),
                            .init(color: .black, location: 1),
                        ], in: &layer)
                }
            }
            context.drawLayer { layer in
                layer.opacity = glow
                layer.addFilter(.blur(radius: 12))
                layer.stroke(line, with: colors, style: StrokeStyle(lineWidth: 7, lineJoin: .round))
            }
            context.stroke(line, with: colors, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            // A steep cut fades out at the bottom of the graph.
            fade(
                [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                    .init(color: .black, location: 0.92), .init(color: .clear, location: 1),
                ], in: &context)
        }
    }
}

/// What the height means, while it matters.
private struct GainLabels: View {
    @Environment(\.appTheme) private var theme
    let scale: GraphScale
    let isRight: Bool
    let isShown: Bool

    var body: some View {
        ForEach([scale.limit / 2, -scale.limit / 2], id: \.self) { gain in
            Text("\(gain > 0 ? "+" : "−")\(Int(abs(gain))) dB").font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.secondary)
                .position(x: isRight ? 32 : scale.size.width - 32, y: scale.y(gain))
        }
        .opacity(isShown ? 1 : 0).animation(.easeOut(duration: 0.15), value: isShown)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct PitchLabels: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let scale = GraphScale(size: proxy.size, limit: 12)
            ForEach([20.0, 100, 1000, 10_000], id: \.self) { frequency in
                Text(frequency.hertz).font(.system(size: 11, weight: .medium)).foregroundStyle(theme.secondary)
                    .fixedSize().position(x: max(scale.x(frequency), 30), y: proxy.size.height / 2)
            }
        }
        .frame(height: 14).accessibilityHidden(true)
    }
}

private struct BandReadout: View {
    @Environment(\.appTheme) private var theme
    let band: EqualizerBand
    let scale: GraphScale

    var body: some View {
        let point = scale.point(of: band)
        HStack(spacing: 8) {
            Text(band.frequency.hertz)
            if band.kind.hasGain { Text(band.gain.decibels).foregroundStyle(theme.secondary) }
        }
        .font(.footnote.weight(.semibold)).monospacedDigit().dynamicTypeSize(...DynamicTypeSize.large).fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 7)
        // Not glass, which would have to be worked out again at every step.
        .background {
            Capsule().fill(theme.elevated).strokeBorder(theme.accent.opacity(0.16), lineWidth: 1)
        }
        // Above the finger, over the presets if need be.
        .position(x: min(max(point.x, 76), max(76, scale.size.width - 76)), y: point.y - 48)
        .transition(.opacity).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Dragged to change its band, tapped to pick it, and tapped twice to put its gain back to zero.
private struct BandHandle: View {
    @Environment(\.appTheme) private var theme
    let equalizer: EqualizerStore
    let slot: EqualizerLayout.Slot
    let number: Int
    let isSelected: Bool
    let scale: GraphScale
    @Binding var grip: Grip?
    @State private var lastTap = Date.distantPast
    /// How far a finger moves before the band follows, so that a tap doesn't nudge it.
    private static let slack: CGFloat = 4

    var body: some View {
        let band = slot.band, isDragged = grip?.band == slot.id
        let color = EqualizerColors.color(for: band.frequency)
        ZStack {
            Circle().fill(color).frame(width: 14, height: 14)
                .overlay { Circle().strokeBorder(theme.background, lineWidth: 2).padding(-2) }
                .opacity(isSelected ? 0 : 1)
            Circle().fill(.white).frame(width: 28, height: 28)
                .overlay { Circle().strokeBorder(color, lineWidth: 3) }
                .overlay {
                    Text("\(number)").font(.footnote.weight(.bold)).foregroundStyle(.black).monospacedDigit()
                        .dynamicTypeSize(...DynamicTypeSize.large)
                }
                .shadow(color: color.opacity(0.8), radius: isDragged ? 16 : 9)
                .scaleEffect(isDragged ? 1.2 : isSelected ? 1 : 0.4).opacity(isSelected ? 1 : 0)
        }
        .animation(.snappy(duration: 0.25), value: isSelected).animation(.snappy(duration: 0.2), value: isDragged)
        .frame(width: 44, height: 44).contentShape(.circle)
        .gesture(HandleDrag(onChange: follow))
        .accessibilityElement()
        .accessibilityLabel("Band \(number), \(band.kind.title), \(band.frequency.hertz)")
        .accessibilityValue(band.kind.hasGain ? band.gain.decibels : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { equalizer.select(slot.id) }
        .accessibilityAdjustableAction { direction in
            equalizer.select(slot.id)
            equalizer.change(slot.id) { $0.gain += direction == .increment ? 0.5 : -0.5 }
        }
        .position(scale.point(of: band))
    }

    private func follow(_ phase: UIGestureRecognizer.State, _ point: CGPoint) {
        switch phase {
        case .began:
            guard equalizer.layout[slot.id] != nil else { return }
            grip = Grip(band: slot.id, start: point, limit: scale.limit)
            equalizer.select(slot.id)
        case .changed:
            // Another handle may have been taken hold of since.
            guard let grip, grip.band == slot.id else { return }
            if let offset = grip.offset {
                move(to: CGPoint(x: point.x - offset.width, y: point.y - offset.height))
            } else if hypot(point.x - grip.start.x, point.y - grip.start.y) > Self.slack {
                let middle = scale.point(of: slot.band)
                self.grip?.offset = CGSize(width: point.x - middle.x, height: point.y - middle.y)
            }
        default:
            guard let grip, grip.band == slot.id else { return }
            withAnimation(.snappy) { self.grip = nil }
            if phase == .ended, grip.offset == nil { tap() }
        }
    }

    private func tap() {
        let isSecond = lastTap.timeIntervalSinceNow > -0.35
        lastTap = isSecond ? .distantPast : .now
        if isSecond, slot.band.kind.hasGain { withAnimation(.snappy) { equalizer.change(slot.id) { $0.gain = 0 } } }
    }

    private func move(to point: CGPoint) {
        equalizer.change(slot.id) { band in
            band.frequency = scale.frequency(at: point.x).rounded(toDigits: 3)
            guard band.kind.hasGain else { return }
            let gain = scale.gain(at: point.y)
            // Zero is easy to find again.
            band.gain =
                abs(gain) < scale.limit / 40 ? 0 : min(max(gain, -scale.limit), scale.limit).rounded(toPlaces: 1)
        }
    }
}

/// Where pitches and gains are on the graph. The curve runs from edge to edge of the screen, while the handles
/// stay far enough inside to be dragged.
private struct GraphScale: Equatable {
    static let inset: CGFloat = 26
    let size: CGSize
    let limit: Double

    private var width: CGFloat { max(size.width - Self.inset * 2, 1) }
    /// How far the curve goes past the handles' range on either side, as a share of it.
    var reach: Double { Self.inset / width }

    func x(_ frequency: Double) -> CGFloat { x(share: EqualizerColors.share(of: frequency)) }
    /// Where a share of the pitches is.
    func x(share: Double) -> CGFloat { Self.inset + share * width }
    func y(_ gain: Double) -> CGFloat { (0.5 - gain / limit / 2) * size.height }
    func point(of band: EqualizerBand) -> CGPoint {
        CGPoint(x: x(band.frequency), y: y(band.kind.hasGain ? band.gain : 0))
    }
    func frequency(at x: CGFloat) -> Double {
        EqualizerColors.frequency(at: min(max((x - Self.inset) / width, 0), 1))
    }
    func gain(at y: CGFloat) -> Double { (0.5 - y / max(size.height, 1)) * 2 * limit }
}

/// Colours for pitches, from warm bass to cool treble.
enum EqualizerColors {
    static let stops = [
        Color(red: 1, green: 0.33, blue: 0.42), Color(red: 0.76, green: 0.36, blue: 1),
        Color(red: 0.27, green: 0.52, blue: 1), Color(red: 0.1, green: 0.8, blue: 0.9),
    ]
    private static let low = log(EqualizerBand.frequencies.lowerBound)
    private static let high = log(EqualizerBand.frequencies.upperBound)

    /// How far up the range of hearing a pitch is, from 0 to 1.
    static func share(of frequency: Double) -> Double { (log(frequency) - low) / (high - low) }
    static func frequency(at share: Double) -> Double { exp(low + share * (high - low)) }

    static func color(for frequency: Double) -> Color { color(at: share(of: frequency)) }
    /// The nearest of 32 colours, for controls that are costly to colour again and don't need the exact one.
    static func shade(for frequency: Double) -> Int { Int((share(of: frequency) * 32).rounded()) }
    static func color(shade: Int) -> Color { color(at: Double(shade) / 32) }
    static func color(at share: Double) -> Color {
        let place = min(max(share, 0), 1) * Double(stops.count - 1), index = min(Int(place), stops.count - 2)
        return stops[index].mix(with: stops[index + 1], by: place - Double(index))
    }
    static let gradient = LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
}

/// The line for a set of bands. It glides from one set to the next.
struct ResponseCurve: Shape {
    /// Heights from left to right, where 1 is the top and -1 the bottom.
    private var heights: Heights
    private var isFilled = false

    /// `reach` is how far the line goes past the range of hearing on either side, as a share of it.
    init(bands: [EqualizerBand], limit: Double, reach: Double = 0, steps: Int = 160) {
        let frequencies = (0...steps).map {
            EqualizerColors.frequency(at: Double($0) / Double(steps) * (1 + 2 * reach) - reach)
        }
        heights = Heights(
            values: Equalizer.response(of: bands, at: frequencies).map { min(max($0 / limit, -1.1), 1.1) })
    }

    var animatableData: Heights {
        get { heights }
        set { heights = newValue }
    }

    /// The area between the line and zero.
    func filled() -> ResponseCurve {
        var copy = self
        copy.isFilled = true
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let values = heights.values
        guard values.count > 1 else { return Path() }
        return Path { path in
            if isFilled { path.move(to: CGPoint(x: rect.minX, y: rect.midY)) }
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: rect.midY - rect.height / 2 * value)
                if index == 0, !isFilled { path.move(to: point) } else { path.addLine(to: point) }
            }
            if isFilled {
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                path.closeSubpath()
            }
        }
    }

    struct Heights: VectorArithmetic {
        var values: [Double] = []
        static let zero = Heights()

        /// An empty one stands for all zeros.
        private static func combine(_ a: Heights, _ b: Heights, _ change: (Double, Double) -> Double) -> Heights {
            let count = max(a.values.count, b.values.count)
            return Heights(
                values: (0..<count).map {
                    change($0 < a.values.count ? a.values[$0] : 0, $0 < b.values.count ? b.values[$0] : 0)
                })
        }
        static func + (a: Heights, b: Heights) -> Heights { combine(a, b, +) }
        static func - (a: Heights, b: Heights) -> Heights { combine(a, b, -) }
        mutating func scale(by factor: Double) { for index in values.indices { values[index] *= factor } }
        var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
    }
}

/// The playing music's spectrum as faint bars that rise from the bottom of the graph, after the equalizer. They
/// rest while it's off.
private struct EqualizerSpectrum: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface

    var body: some View {
        if !reduceMotion {
            SpectrumBars(
                meter: interface.levels,
                moving: interface.isPlaying && !interface.expanded && store.player.equalizer.isOn
            )
            // Fades the bars by covering them, which is cheaper than masking something that never stands still.
            .overlay {
                LinearGradient(
                    colors: [theme.surface.opacity(0), theme.surface.opacity(0.75)], startPoint: .top,
                    endPoint: .bottom
                )
                .padding(.horizontal, 1)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Plain layers, like the bars beside the playing song, since they change with every frame.
private struct SpectrumBars: UIViewRepresentable {
    let meter: AudioLevelMeter
    let moving: Bool

    func makeUIView(context: Context) -> BarsView { BarsView(meter: meter) }
    func updateUIView(_ view: BarsView, context: Context) { view.moving = moving }

    final class BarsView: UIView {
        private let meter: AudioLevelMeter
        private let bars = (0..<AudioLevelMeter.spectrumBands).map { _ in CALayer() }
        private var motion = BarMotion(count: AudioLevelMeter.spectrumBands)
        private var clock: CADisplayLink?
        var moving = false { didSet { if moving != oldValue { run() } } }

        init(meter: AudioLevelMeter) {
            self.meter = meter
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            for (index, bar) in bars.enumerated() {
                let share = (Double(index) + 0.5) / Double(bars.count)
                bar.backgroundColor = UIColor(EqualizerColors.color(at: share).opacity(0.45)).cgColor
                layer.addSublayer(bar)
            }
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // The clock holds on to the view, so it ends as the view leaves the screen.
            clock?.invalidate()
            clock = nil
            run()
        }

        private func run() {
            guard window != nil else { return }
            if clock == nil {
                let clock = CADisplayLink(target: self, selector: #selector(step))
                clock.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                clock.add(to: .main, forMode: .common)
                self.clock = clock
            }
            clock?.isPaused = !moving && motion.isResting
        }

        @objc private func step(_ clock: CADisplayLink) {
            motion.step(toward: moving ? meter.spectrum : [], at: clock.targetTimestamp)
            place()
            if !moving, motion.isResting { clock.isPaused = true }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        private func place() {
            let inset = GraphScale.inset, pitch = max(0, bounds.width - inset * 2) / CGFloat(bars.count)
            let width = min(pitch * 0.5, 5)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, bar) in bars.enumerated() {
                let height = bounds.height * 0.52 * motion.heights[index]
                bar.frame = CGRect(
                    x: inset + pitch * (CGFloat(index) + 0.5) - width / 2, y: bounds.height - height, width: width,
                    height: height)
                bar.cornerRadius = min(width, height) / 2
            }
            CATransaction.commit()
        }
    }
}

/// Follows a finger from the moment it touches a handle, before the list can scroll or the page slide back.
private struct HandleDrag: UIGestureRecognizerRepresentable {
    let onChange: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onChange(recognizer.state, context.converter.location(in: .named("graph")))
    }
}

extension EqualizerBand.Kind {
    var title: String {
        switch self {
        case .bell: "Bell"
        case .lowShelf: "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowCut: "Low Cut"
        case .highCut: "High Cut"
        }
    }

    /// What the shape is for, in a few words.
    var hint: String {
        switch self {
        case .bell: "One part of the sound"
        case .lowShelf: "Bass"
        case .highShelf: "Treble"
        case .lowCut: "Removes lows"
        case .highCut: "Removes highs"
        }
    }
}

extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }

    /// Keeps the first few digits, as 1234 becomes 1230 with three.
    func rounded(toDigits digits: Int) -> Double {
        guard self > 0 else { return self }
        return rounded(toPlaces: digits - 1 - Int(log10(self).rounded(.down)))
    }

    var hertz: String {
        self >= 1000
            ? "\((self / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz"
            : "\(formatted(.number.precision(.fractionLength(0)))) Hz"
    }

    var decibels: String {
        "\(formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))) dB"
    }
}
