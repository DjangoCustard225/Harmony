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
        ScrollView {
            VStack(spacing: 20) {
                PresetChips {
                    name = ""
                    naming = EqualizerPreset(name: "", bands: equalizer.bands)
                }
                VStack(spacing: 20) {
                    BandGraph(selection: $selection)
                    SelectedBand(selection: $selection)
                    HeadroomNote()
                }
                // Disabling alone doesn't stop the handles, which follow the finger with a recognizer of their own.
                .disabled(!equalizer.isOn).allowsHitTesting(equalizer.isOn)
                .saturation(equalizer.isOn ? 1 : 0).opacity(equalizer.isOn ? 1 : 0.4)
            }
            .padding(.vertical, 12)
            .animation(.smooth(duration: 0.3), value: equalizer.isOn)
        }
        .scrollDismissesKeyboard(.interactively).steadyBottom()
        .navigationTitle("Equalizer").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle("Equalizer", isOn: $equalizer.isOn).labelsHidden().toggleStyle(.switch).tint(theme.switchTint)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .pageBackground()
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

/// Reads the bands by itself, as do the views below, so the rest of the page stays as it is while one is dragged.
private struct BandGraph: View {
    @Environment(AppStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Binding var selection: Int

    var body: some View {
        @Bindable var equalizer = store.player.equalizer
        VStack(spacing: 20) {
            EqualizerGraph(bands: $equalizer.bands, selection: $selection)
                .frame(height: sizeClass == .regular ? 340 : 270)
            BandPicker(bands: $equalizer.bands, selection: $selection).padding(.horizontal, 16)
        }
    }
}

/// The settings of the band that's picked, if there are any bands.
private struct SelectedBand: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: Int

    var body: some View {
        @Bindable var equalizer = store.player.equalizer
        Group {
            if equalizer.bands.indices.contains(selection) {
                BandCard(band: $equalizer.bands[selection], number: selection + 1) {
                    withAnimation(.snappy) {
                        equalizer.bands.remove(at: selection)
                        selection = max(0, min(selection, equalizer.bands.count - 1))
                    }
                }
                .frame(maxWidth: 640).padding(.horizontal, 16)
            }
        }
        .onChange(of: equalizer.bands.count) { _, count in selection = max(0, min(selection, count - 1)) }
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
                        chip { Image(systemName: "headphones") }
                    }
                    .accessibilityLabel("Headphones and Presets").id(Self.start)
                    if used == nil, !equalizer.bands.isEmpty {
                        Button(action: save) { chip { Label("Save", systemImage: "plus") } }
                            .accessibilityLabel("Save as Preset").transition(.scale(0.8).combined(with: .opacity))
                    }
                    ForEach(equalizer.presets + EqualizerPreset.builtIn, id: \.self) { preset in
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
            .onAppear { reader.scrollTo(used, anchor: .center) }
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
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(isSelected ? .black : theme.secondary)
                        .frame(width: 30, height: 30)
                        .background(
                            EqualizerColors.color(for: bands[index].frequency).opacity(isSelected ? 1 : 0), in: .circle)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if bands.count < Equalizer.maximumBands {
                button("Add Band") {
                    withAnimation(.snappy) {
                        bands.append(Equalizer.newBand(among: bands))
                        selection = bands.count - 1
                    }
                } label: {
                    Image(systemName: "plus").foregroundStyle(theme.accent).frame(width: 30, height: 30)
                        .background(theme.elevated, in: .circle)
                }
            }
        }
        .font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.large)
        .animation(.snappy(duration: 0.25), value: selection)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func button(_ title: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View
    {
        Button(action: action) { label().frame(maxWidth: 52).frame(height: 40).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }
}

/// Exact settings for one band, in its colour.
private struct BandCard: View {
    @Environment(\.appTheme) private var theme
    @Binding var band: EqualizerBand
    let number: Int
    let remove: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text(band.kind.title).font(.headline).contentTransition(.opacity)
                Spacer()
                Button("Remove Band", systemImage: "trash", action: remove).labelStyle(.iconOnly)
                    .font(.subheadline).foregroundStyle(theme.secondary).frame(width: 44, height: 28)
                    .contentShape(.rect).buttonStyle(.plain).padding(.trailing, -12)
            }
            BandKindPicker(kind: $band.kind)
            BandValue(
                title: "Frequency", unit: "Hz", value: $band.frequency, range: EqualizerBand.frequencies,
                logarithmic: true, places: 0)
            if band.kind.hasGain {
                BandValue(
                    title: "Gain", unit: "dB", value: $band.gain, range: EqualizerBand.gains, sliding: -12...12,
                    neutral: 0)
            }
            BandValue(
                title: "Q", unit: "", value: $band.q, range: EqualizerBand.qs, logarithmic: true, places: 2,
                ends: ("Wide", "Narrow"))
        }
        .padding(18).background(theme.surface, in: .rect(cornerRadius: 26))
        .tint(EqualizerColors.color(for: band.frequency))
        .accessibilityElement(children: .contain).accessibilityLabel("Band \(number)")
    }
}

/// The kinds of band, each drawn as the curve it makes.
private struct BandKindPicker: View {
    @Environment(\.appTheme) private var theme
    @Binding var kind: EqualizerBand.Kind

    var body: some View {
        HStack(spacing: 6) {
            ForEach(EqualizerBand.Kind.allCases, id: \.self) { choice in
                let isSelected = choice == kind
                Button {
                    withAnimation(.snappy) { kind = choice }
                } label: {
                    ResponseCurve(
                        bands: [EqualizerBand(choice, frequency: 632, gain: 12, q: choice == .bell ? 1.2 : 0.7)],
                        limit: 15, reach: -0.24, steps: 40
                    )
                    .stroke(
                        isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(theme.secondary),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 36, height: 28).clipped()
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background {
                        RoundedRectangle(cornerRadius: 13).fill(.tint).opacity(isSelected ? 0.18 : 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(choice.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: kind)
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
    /// Where the slider's fill starts, if not at its left end.
    var neutral: Double?
    /// What the slider's ends mean.
    var ends: (String, String)?

    var body: some View {
        let sliding = sliding ?? range
        let ends = logarithmic ? log(sliding.lowerBound)...log(sliding.upperBound) : sliding
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(theme.secondary)
                Spacer()
                TextField(title, value: $value, format: .number.precision(.fractionLength(0...places)))
                    .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation).submitLabel(.done)
                    .fontWeight(.semibold).monospacedDigit().frame(maxWidth: 120)
                if !unit.isEmpty { Text(unit).foregroundStyle(theme.secondary) }
            }
            .font(.subheadline)
            Slider(
                value: Binding {
                    min(max(logarithmic ? log(value) : value, ends.lowerBound), ends.upperBound)
                } set: {
                    value = logarithmic ? exp($0).rounded(toDigits: 3) : $0.rounded(toPlaces: places)
                }, in: ends, neutralValue: neutral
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
