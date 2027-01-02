import HarmonyCore
import SwiftUI

/// Shapes the sound with up to ten bands, by dragging them on a graph or setting exact numbers.
struct EqualizerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var naming: EqualizerPreset?
    @State private var name = ""

    var body: some View {
        @Bindable var equalizer = store.player.equalizer
        let height: CGFloat = sizeClass == .regular ? 370 : 300
        ScrollView {
            VStack(spacing: 20) {
                PresetChips {
                    name = ""
                    naming = EqualizerPreset(name: "", bands: equalizer.bands)
                }
                VStack(spacing: 20) {
                    EqualizerGraph().frame(height: height).padding(.horizontal, 16)
                    BandPicker().padding(.horizontal, 16)
                    SelectedBand()
                    HeadroomNote()
                }
                // Disabling alone doesn't stop the handles, which follow the finger with a recognizer of their own.
                .disabled(!equalizer.isOn).allowsHitTesting(equalizer.isOn)
                .saturation(equalizer.isOn ? 1 : 0).opacity(equalizer.isOn ? 1 : 0.4)
                .overlay(alignment: .top) {
                    if !equalizer.isOn {
                        Button("Turn On") { equalizer.isOn = true }
                            .font(.headline).buttonStyle(.glass).controlSize(.large).frame(height: height)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.vertical, 12)
            .animation(.smooth(duration: 0.3), value: equalizer.isOn)
        }
        .steadyBottom()
        .navigationTitle("Equalizer").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle("Equalizer", isOn: $equalizer.isOn).labelsHidden().toggleStyle(.switch).tint(theme.switchTint)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .pageBackground()
        .alert("Save as Preset", isPresented: $naming.isPresent()) {
            TextField("Preset Name", text: $name).textInputAutocapitalization(.words)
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

/// Reads the bands by itself, as do the views below, so the rest of the page stays as it is while one is dragged.
private struct SelectedBand: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let equalizer = store.player.equalizer, layout = equalizer.layout
        // Holds its place, so the card has something to fade in and out of.
        ZStack {
            if let slot = layout.selected {
                let number = (layout.slots.firstIndex(of: slot) ?? 0) + 1
                BandCard(equalizer: equalizer, slot: slot, number: number, canRemove: layout.canRemove)
                    .frame(maxWidth: 640).padding(.horizontal, 16)
            }
        }
    }
}

private struct HeadroomNote: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme

    var body: some View {
        let headroom = Equalizer.headroom(for: store.player.equalizer.bands)
        if headroom < -0.05 {
            Text(
                "Plays \(-headroom, format: .number.precision(.fractionLength(0...1))) dB quieter so boosts don’t distort."
            )
            .font(.footnote).foregroundStyle(theme.secondary).padding(.horizontal, 16)
        }
    }
}

/// Every preset a tap away, after the way to headphone corrections and the rest.
private struct PresetChips: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    let save: () -> Void
    private static let start = "start"

    var body: some View {
        let equalizer = store.player.equalizer, used = equalizer.preset
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    NavigationLink {
                        EqualizerPresetsView()
                    } label: {
                        chip { Label("Headphones", systemImage: "headphones") }
                    }
                    .accessibilityLabel("Headphones and Presets").id(Self.start)
                    // Bands of the user's own that aren't a preset yet.
                    if equalizer.canSave || equalizer.custom != nil {
                        Button {
                            withAnimation(.smooth(duration: 0.45)) { equalizer.useCustom() }
                        } label: {
                            chip(isUsed: equalizer.canSave && equalizer.isOn) { Text("Custom") }
                        }
                        .accessibilityLabel("Custom").accessibilityAddTraits(equalizer.canSave ? .isSelected : [])
                        .transition(.scale(0.8).combined(with: .opacity))
                    }
                    if equalizer.canSave {
                        Button(action: save) { chip { Label("Save", systemImage: "plus") } }
                            .accessibilityLabel("Save as Preset").transition(.scale(0.8).combined(with: .opacity))
                    }
                    let own = equalizer.presets
                    ForEach(own + EqualizerPreset.builtIn.filter { !own.contains($0) }, id: \.self) { preset in
                        let isUsed = preset == used
                        Button {
                            withAnimation(.smooth(duration: 0.45)) { equalizer.use(preset) }
                        } label: {
                            chip(isUsed: isUsed && equalizer.isOn) { Text(preset.name) }
                        }
                        .accessibilityLabel(preset.name).accessibilityAddTraits(isUsed ? .isSelected : []).id(preset)
                    }
                }
                .buttonStyle(.plain).padding(.horizontal, 16)
                .animation(.snappy, value: used)
            }
            .scrollIndicators(.never)
            .onChange(of: used) { _, used in
                withAnimation(.smooth) {
                    if let used { reader.scrollTo(used, anchor: .center) } else { reader.scrollTo(Self.start) }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: used) { _, new in new != nil }
    }

    private func chip(isUsed: Bool = false, @ViewBuilder label: () -> some View) -> some View {
        // Two texts that cross-fade, since a changing colour jumps while the capsule behind it still fades.
        ZStack {
            label().foregroundStyle(theme.accent).opacity(isUsed ? 0 : 1)
            label().foregroundStyle(theme.background).opacity(isUsed ? 1 : 0).accessibilityHidden(true)
        }
        .font(.subheadline.weight(.medium)).lineLimit(1)
        .padding(.horizontal, 15).frame(minHeight: 36)
        .background(isUsed ? theme.accent : theme.elevated, in: .capsule).contentShape(.capsule)
    }
}

/// A button for each band, for picking those that sit on top of each other, and one that adds another.
private struct BandPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme

    var body: some View {
        let equalizer = store.player.equalizer, layout = equalizer.layout
        HStack(spacing: 0) {
            ForEach(Array(layout.slots.enumerated()), id: \.element.id) { index, slot in
                BandButton(
                    equalizer: equalizer, id: slot.id, number: index + 1, frequency: slot.band.frequency,
                    isSelected: slot.id == layout.selection)
            }
            if !layout.isFull {
                Button {
                    withAnimation(.snappy) { equalizer.addBand() }
                } label: {
                    Image(systemName: "plus").foregroundStyle(theme.accent).frame(width: 30, height: 30)
                        .background(theme.elevated, in: .circle).bandTarget()
                }
                .accessibilityLabel("Add Band")
            }
        }
        .buttonStyle(.plain).font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.large)
        .animation(.snappy(duration: 0.25), value: layout.selection)
        .sensoryFeedback(.selection, trigger: layout.selection)
    }
}

/// Takes plain values, as do the views below, so that SwiftUI can leave out those a change has nothing to do with.
private struct BandButton: View {
    @Environment(\.appTheme) private var theme
    let equalizer: EqualizerStore
    let id: Int
    let number: Int
    let frequency: Double
    let isSelected: Bool

    var body: some View {
        Button {
            equalizer.select(id)
        } label: {
            Text("\(number)").monospacedDigit().foregroundStyle(isSelected ? .black : theme.secondary)
                .frame(width: 30, height: 30)
                .background(EqualizerColors.color(for: frequency).opacity(isSelected ? 1 : 0), in: .circle)
                .bandTarget()
        }
        .accessibilityLabel("Band \(number)").accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension View {
    /// Makes a small circle easy to hit.
    fileprivate func bandTarget() -> some View { frame(maxWidth: 52).frame(height: 40).contentShape(.rect) }
}

/// Exact settings for one band, in its colour.
private struct BandCard: View {
    @Environment(\.appTheme) private var theme
    let equalizer: EqualizerStore
    let slot: EqualizerLayout.Slot
    let number: Int
    let canRemove: Bool

    var body: some View {
        let id = slot.id, band = slot.band, shade = EqualizerColors.shade(for: band.frequency)
        VStack(spacing: 18) {
            BandTitle(equalizer: equalizer, id: id, kind: band.kind, shade: shade, canRemove: canRemove)
            BandValue(
                equalizer: equalizer, id: id, key: \.frequency, value: band.frequency, shade: shade,
                title: "Frequency", unit: "Hz", range: EqualizerBand.frequencies, logarithmic: true, places: 0)
            if band.kind.hasGain {
                BandValue(
                    equalizer: equalizer, id: id, key: \.gain, value: band.gain, shade: shade,
                    title: "Gain", unit: "dB", range: -12...12, neutral: 0)
            }
            BandValue(
                equalizer: equalizer, id: id, key: \.q, value: band.q, shade: shade,
                title: "Width", unit: "Q", range: EqualizerBand.qs, logarithmic: true, places: 2,
                low: "Wide", high: "Narrow")
        }
        .padding(18).background(theme.surface, in: .rect(cornerRadius: 26))
        .accessibilityElement(children: .contain).accessibilityLabel("Band \(number)")
    }
}

/// Names the band's shape, in a menu of them all.
private struct BandTitle: View {
    @Environment(\.appTheme) private var theme
    let equalizer: EqualizerStore
    let id: Int
    let kind: EqualizerBand.Kind
    let shade: Int
    let canRemove: Bool

    /// Each shape, drawn as the curve it makes.
    private static let icons = Dictionary(
        uniqueKeysWithValues: EqualizerBand.Kind.allCases.map { kind in
            let band = EqualizerBand(kind, frequency: 632, gain: 12, q: kind == .bell ? 1.2 : 0.7)
            let curve = ResponseCurve(bands: [band], limit: 15, reach: -0.24, steps: 40)
            let area = CGRect(x: 0, y: 0, width: 30, height: 22)
            // Raises from zero sit in the upper half and cuts in the lower one, so each is moved to the middle.
            let rise = kind.hasGain ? area.height * 0.2 : area.height * -0.2
            let image = UIGraphicsImageRenderer(size: area.size).image { _ in
                let line = UIBezierPath(
                    cgPath: curve.path(in: area.insetBy(dx: 1, dy: 0).offsetBy(dx: 0, dy: rise)).cgPath)
                line.lineWidth = 2
                line.lineCapStyle = .round
                line.lineJoinStyle = .round
                line.stroke()
            }
            return (kind, Image(uiImage: image.withRenderingMode(.alwaysTemplate)))
        })

    var body: some View {
        HStack {
            Menu {
                // Not a picker, which leaves out the hints.
                ForEach(EqualizerBand.Kind.allCases, id: \.self) { choice in
                    Toggle(
                        isOn: Binding {
                            choice == kind
                        } set: { _ in
                            withAnimation(.snappy) { equalizer.change(id) { $0.kind = choice } }
                        }
                    ) {
                        Text(choice.title)
                        Text(choice.hint)
                        Self.icons[choice]
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Self.icons[kind]?.foregroundStyle(EqualizerColors.color(shade: shade))
                    Text(kind.title).font(.headline)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                        .foregroundStyle(theme.secondary)
                }
                .frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Shape").accessibilityValue(kind.title)
            Spacer()
            Button("Remove Band", systemImage: "trash") { withAnimation(.snappy) { equalizer.removeBand(id) } }
                .labelStyle(.iconOnly).font(.subheadline).foregroundStyle(theme.secondary)
                .frame(width: 44, height: 36).contentShape(.rect).buttonStyle(.plain).padding(.trailing, -12)
                .disabled(!canRemove).opacity(canRemove ? 1 : 0.35)
        }
        .sensoryFeedback(.selection, trigger: kind)
    }
}

/// A slider, with its number above it.
private struct BandValue: View {
    @Environment(\.appTheme) private var theme
    let equalizer: EqualizerStore
    let id: Int
    let key: WritableKeyPath<EqualizerBand, Double>
    let value: Double
    let shade: Int
    let title: String
    let unit: String
    let range: ClosedRange<Double>
    /// Spaces the slider evenly in pitch instead of in hertz.
    var logarithmic = false
    var places = 1
    /// Where the slider's fill starts, if not at its left end.
    var neutral: Double?
    /// What the slider's ends mean.
    var low = ""
    var high = ""

    var body: some View {
        let ends = logarithmic ? log(range.lowerBound)...log(range.upperBound) : range
        let number = value.formatted(.number.precision(.fractionLength(0...places)))
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(theme.secondary)
                Spacer()
                Text(number).fontWeight(.semibold).monospacedDigit()
                Text(unit).foregroundStyle(theme.secondary)
            }
            .font(.subheadline)
            HStack(spacing: 8) {
                if !low.isEmpty { Text(low).font(.caption).foregroundStyle(theme.secondary) }
                BandSlider(
                    value: min(max(logarithmic ? log(value) : value, ends.lowerBound), ends.upperBound), range: ends,
                    neutral: neutral, shade: shade, label: title,
                    spokenValue: "\(number) \(unit)"
                ) { new in
                    equalizer.change(id) {
                        $0[keyPath: key] = logarithmic ? exp(new).rounded(toDigits: 3) : new.rounded(toPlaces: places)
                    }
                }
                if !high.isEmpty { Text(high).font(.caption).foregroundStyle(theme.secondary) }
            }
        }
    }
}

/// The system's slider without SwiftUI's wrapping, which lays all of it out again at every step.
private struct BandSlider: UIViewRepresentable {
    let value: Double
    let range: ClosedRange<Double>
    let neutral: Double?
    let shade: Int
    let label: String
    let spokenValue: String
    let onChange: (Double) -> Void

    @MainActor final class Coordinator {
        var onChange: (Double) -> Void = { _ in }
        var shade: Int?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UISlider {
        let coordinator = context.coordinator
        let slider = UISlider(
            frame: .zero,
            primaryAction: UIAction { [weak coordinator] action in
                if let slider = action.sender as? UISlider { coordinator?.onChange(Double(slider.value)) }
            })
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        if let neutral {
            slider.trackConfiguration = UISlider.TrackConfiguration(
                allowsTickValuesOnly: false,
                neutralValue: Float((neutral - range.lowerBound) / (range.upperBound - range.lowerBound)), ticks: [])
        }
        slider.accessibilityLabel = label
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.onChange = onChange
        if !slider.isTracking, slider.value != Float(value) { slider.value = Float(value) }
        if context.coordinator.shade != shade {
            context.coordinator.shade = shade
            slider.tintColor = UIColor(EqualizerColors.color(shade: shade))
        }
        slider.accessibilityValue = spokenValue
    }
}
