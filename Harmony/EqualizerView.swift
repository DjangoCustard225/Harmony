import HarmonyCore
import SwiftUI

/// Shapes the sound with up to ten bands, by dragging them on a graph or setting exact numbers.
struct EqualizerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @State private var selection = 0
    @State private var naming: EqualizerPreset?
    @State private var name = ""

    var body: some View {
        @Bindable var equalizer = store.player.equalizer
        let headroom = Equalizer.headroom(for: equalizer.bands)
        List {
            Section {
                Toggle("Equalizer", isOn: $equalizer.isOn).tint(theme.switchTint)
                NavigationLink {
                    EqualizerPresetsView()
                } label: {
                    LabeledContent("Preset", value: equalizer.preset?.name ?? "Custom")
                }
            }
            .listRowBackground(theme.surface)
            Section {
                VStack(spacing: 12) {
                    EqualizerGraph(bands: $equalizer.bands, selection: $selection)
                    BandPicker(bands: $equalizer.bands, selection: $selection)
                }
                .padding(.vertical, 4)
            } footer: {
                if headroom < -0.05 {
                    Text(
                        "Plays \(-headroom, format: .number.precision(.fractionLength(0...1))) dB quieter so boosts don’t distort."
                    )
                }
            }
            .listRowBackground(theme.surface).listRowSeparator(.hidden)
            .disabled(!equalizer.isOn).opacity(equalizer.isOn ? 1 : 0.4)
            if equalizer.isOn {
                if equalizer.bands.indices.contains(selection) {
                    BandControls(band: $equalizer.bands[selection], number: selection + 1) {
                        equalizer.bands.remove(at: selection)
                        selection = max(0, min(selection, equalizer.bands.count - 1))
                    }
                    .listRowBackground(theme.surface)
                }
                if equalizer.preset == nil, !equalizer.bands.isEmpty {
                    Button("Save as Preset", systemImage: "square.and.arrow.down") {
                        name = ""
                        naming = EqualizerPreset(name: "", bands: equalizer.bands)
                    }
                    .listRowBackground(theme.surface)
                }
            }
        }
        .animation(.default, value: equalizer.isOn)
        .listSectionSpacing(.compact).scrollIndicators(.never).scrollDismissesKeyboard(.interactively).steadyBottom()
        .navigationTitle("Equalizer").navigationBarTitleDisplayMode(.inline)
        .pageBackground()
        .onChange(of: equalizer.bands.count) { _, count in selection = max(0, min(selection, count - 1)) }
        .alert("Save as Preset", isPresented: $naming.isPresent()) {
            TextField("Preset name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard var preset = naming else { return }
                preset.name = name.isEmpty ? "My Preset" : name
                equalizer.add(preset)
            }
        }
    }
}

/// The curve the bands add up to, with a handle for each: sideways for its pitch, up and down for its gain.
private struct EqualizerGraph: View {
    @Environment(\.appTheme) private var theme
    @Binding var bands: [EqualizerBand]
    @Binding var selection: Int
    /// The gain at the top while a handle is dragged, so the graph doesn't change scale under the finger.
    @State private var heldLimit: Double?
    /// The dragged handle, and how far from its middle the finger took hold of it.
    @State private var drag: (band: Int, offset: CGSize)?

    private static let handle: CGFloat = 26
    private static let low = log(EqualizerBand.frequencies.lowerBound)
    private static let high = log(EqualizerBand.frequencies.upperBound)

    private var limit: Double { heldLimit ?? (bands.contains { $0.kind.hasGain && abs($0.gain) > 12 } ? 24 : 12) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(in: context, size: size) }.accessibilityHidden(true)
                ForEach(bands.indices, id: \.self) { index in
                    handle(index, in: size).position(point(of: bands[index], in: size))
                        .zIndex(index == selection ? 1 : 0)
                }
            }
            .coordinateSpace(.named("graph"))
        }
        .frame(height: 220)
        .sensoryFeedback(.selection, trigger: drag?.band) { _, new in new != nil }
    }

    private func handle(_ index: Int, in size: CGSize) -> some View {
        let band = bands[index], isSelected = index == selection
        return Text("\(index + 1)").font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.large)
            .monospacedDigit().foregroundStyle(isSelected ? theme.background : theme.accent)
            .frame(width: Self.handle, height: Self.handle)
            .background(isSelected ? theme.accent : theme.elevated, in: .circle)
            .overlay { Circle().strokeBorder(theme.accent.opacity(isSelected ? 0 : 0.6), lineWidth: 1.5) }
            .frame(width: 44, height: 44).contentShape(.circle)
            .gesture(
                HandleDrag { phase, point in
                    switch phase {
                    case .began:
                        let middle = self.point(of: band, in: size)
                        drag = (index, CGSize(width: point.x - middle.x, height: point.y - middle.y))
                        heldLimit = limit
                        selection = index
                    case .changed:
                        guard let drag, drag.band == index else { return }
                        move(
                            index, to: CGPoint(x: point.x - drag.offset.width, y: point.y - drag.offset.height),
                            in: size)
                    default:
                        drag = nil
                        heldLimit = nil
                    }
                }
            )
            .accessibilityElement()
            .accessibilityLabel("Band \(index + 1), \(band.kind.title), \(band.frequency.hertz)")
            .accessibilityValue(band.kind.hasGain ? band.gain.decibels : "")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { selection = index }
            .accessibilityAdjustableAction { direction in
                selection = index
                bands[index].gain += direction == .increment ? 0.5 : -0.5
            }
    }

    private func move(_ index: Int, to point: CGPoint, in size: CGSize) {
        var band = bands[index]
        let share = min(max(point.x / size.width, 0), 1)
        band.frequency = exp(Self.low + share * (Self.high - Self.low)).rounded(toDigits: 3)
        if band.kind.hasGain {
            let gain = (0.5 - point.y / size.height) * 2 * limit
            // Zero is easy to find again.
            band.gain = abs(gain) < limit / 40 ? 0 : min(max(gain, -limit), limit).rounded(toPlaces: 1)
        }
        if band != bands[index] { bands[index] = band }
    }

    private func x(_ frequency: Double, _ size: CGSize) -> CGFloat {
        (log(frequency) - Self.low) / (Self.high - Self.low) * size.width
    }

    private func y(_ gain: Double, _ size: CGSize) -> CGFloat { (0.5 - gain / limit / 2) * size.height }

    private func point(of band: EqualizerBand, in size: CGSize) -> CGPoint {
        CGPoint(x: x(band.frequency, size), y: y(band.kind.hasGain ? band.gain : 0, size))
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        func line(from: CGPoint, to: CGPoint, _ opacity: Double) {
            context.stroke(
                Path {
                    $0.move(to: from)
                    $0.addLine(to: to)
                }, with: .color(theme.accent.opacity(opacity)), lineWidth: 0.5)
        }
        func label(_ text: String, at point: CGPoint, _ anchor: UnitPoint) {
            context.draw(
                Text(text).font(.system(size: 10)).foregroundStyle(theme.secondary), at: point, anchor: anchor)
        }
        for frequency in [50.0, 100, 200, 500, 1000, 2000, 5000, 10_000] {
            let x = x(frequency, size)
            line(from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: size.height), 0.12)
            if [100, 1000, 10_000].contains(frequency) {
                let isLast = frequency == 10_000
                label(
                    frequency.hertz, at: CGPoint(x: x + (isLast ? -3 : 3), y: size.height),
                    isLast ? .bottomTrailing : .bottomLeading)
            }
        }
        for gain in [-limit / 2, 0, limit / 2] {
            let y = y(gain, size)
            line(from: CGPoint(x: 0, y: y), to: CGPoint(x: size.width, y: y), gain == 0 ? 0.4 : 0.12)
            if gain != 0 {
                label("\(gain > 0 ? "+" : "−")\(Int(abs(gain)))", at: CGPoint(x: 0, y: y - 1), .bottomLeading)
            }
        }
        let steps = 200
        var curve = Path()
        for step in 0...steps {
            let share = Double(step) / Double(steps)
            let gain = Equalizer.response(of: bands, at: exp(Self.low + share * (Self.high - Self.low)))
            let point = CGPoint(x: share * size.width, y: y(gain, size))
            if step == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
        }
        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        area.addLine(to: CGPoint(x: 0, y: size.height / 2))
        area.closeSubpath()
        // A steep cut leaves the graph at the bottom.
        var context = context
        context.clip(to: Path(CGRect(origin: .zero, size: size)))
        context.fill(area, with: .color(theme.accent.opacity(0.12)))
        context.stroke(curve, with: .color(theme.accent), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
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

/// A button for each band, for picking those that sit on top of each other, and one that adds another.
private struct BandPicker: View {
    @Environment(\.appTheme) private var theme
    @Binding var bands: [EqualizerBand]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(bands.indices, id: \.self) { index in
                let isSelected = index == selection
                button("Band \(index + 1)") {
                    selection = index
                } label: {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(isSelected ? theme.background : theme.accent)
                        .frame(width: 28, height: 28)
                        .background(isSelected ? theme.accent : theme.accent.opacity(0.08), in: .circle)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if bands.count < Equalizer.maximumBands {
                button("Add Band") {
                    bands.append(Equalizer.newBand(among: bands))
                    selection = bands.count - 1
                } label: {
                    Image(systemName: "plus").foregroundStyle(theme.accent).frame(width: 28, height: 28)
                }
            }
        }
        .font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.large)
    }

    private func button(_ title: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View
    {
        Button(action: action) { label().frame(maxWidth: 48).frame(height: 40).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }
}

/// Exact settings for one band.
private struct BandControls: View {
    @Binding var band: EqualizerBand
    let number: Int
    let remove: () -> Void

    var body: some View {
        Section {
            Picker("Type", selection: $band.kind) {
                ForEach(EqualizerBand.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            BandValue(
                title: "Frequency", unit: "Hz", value: $band.frequency, range: EqualizerBand.frequencies,
                logarithmic: true, places: 0)
            if band.kind.hasGain {
                BandValue(title: "Gain", unit: "dB", value: $band.gain, range: EqualizerBand.gains, sliding: -12...12)
            }
            BandValue(
                title: "Q", unit: "", value: $band.q, range: EqualizerBand.qs, logarithmic: true, places: 2,
                ends: ("Wide", "Narrow"))
            Button("Remove Band", role: .destructive, action: remove)
        } header: {
            Text("Band \(number)")
        }
    }
}

/// A number to type, with a slider below it.
private struct BandValue: View {
    @Environment(\.appTheme) private var theme
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// The part of `range` the slider covers.
    var sliding: ClosedRange<Double>?
    /// Spaces the slider evenly in pitch instead of in hertz.
    var logarithmic = false
    var places = 1
    /// What the slider's ends mean.
    var ends: (String, String)?

    var body: some View {
        let sliding = sliding ?? range
        let ends = logarithmic ? log(sliding.lowerBound)...log(sliding.upperBound) : sliding
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                Spacer()
                TextField(title, value: $value, format: .number.precision(.fractionLength(0...places)))
                    .foregroundStyle(theme.secondary).multilineTextAlignment(.trailing).keyboardType(
                        .numbersAndPunctuation
                    ).submitLabel(.done)
                    .monospacedDigit().frame(maxWidth: 120)
                if !unit.isEmpty { Text(unit).foregroundStyle(theme.secondary) }
            }
            Slider(
                value: Binding {
                    min(max(logarithmic ? log(value) : value, ends.lowerBound), ends.upperBound)
                } set: {
                    value = logarithmic ? exp($0).rounded(toDigits: 3) : $0.rounded(toPlaces: places)
                }, in: ends
            ) {
                Text(title)
            } minimumValueLabel: {
                Text(self.ends?.0 ?? "").font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(self.ends?.1 ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityValue("\(value.formatted(.number.precision(.fractionLength(0...places)))) \(unit)")
        }
    }
}

extension EqualizerBand.Kind {
    fileprivate var title: String {
        switch self {
        case .bell: "Bell"
        case .lowShelf: "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowCut: "Low Cut"
        case .highCut: "High Cut"
        }
    }
}

extension Double {
    fileprivate func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }

    /// Keeps the first few digits, as 1234 becomes 1230 with three.
    fileprivate func rounded(toDigits digits: Int) -> Double {
        guard self > 0 else { return self }
        return rounded(toPlaces: digits - 1 - Int(log10(self).rounded(.down)))
    }

    fileprivate var hertz: String {
        self >= 1000
            ? "\((self / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz"
            : "\(formatted(.number.precision(.fractionLength(0)))) Hz"
    }

    fileprivate var decibels: String {
        "\(formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))) dB"
    }
}
