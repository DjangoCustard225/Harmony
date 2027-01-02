import HarmonyCore
import SwiftUI
import UniformTypeIdentifiers

/// Presets that come with the app, the user's own, and corrections for headphones.
struct EqualizerPresetsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @State private var importing = false
    @State private var problem: String?

    var body: some View {
        let equalizer = store.player.equalizer
        List {
            Section {
                NavigationLink {
                    HeadphoneSearchView()
                } label: {
                    Label("Find Your Headphones", systemImage: "headphones")
                }
                Button("Import from File", systemImage: "folder") { importing = true }
            } footer: {
                Text("Corrects the sound of over 5,000 headphones, using measurements collected by AutoEq.")
            }
            .listRowBackground(theme.surface)
            if !equalizer.presets.isEmpty {
                Section("Your Presets") {
                    let presets = equalizer.presets
                    ForEach(presets, id: \.name) { row($0) }
                        .onDelete { equalizer.remove($0.filter(presets.indices.contains).map { presets[$0] }) }
                }
                .listRowBackground(theme.surface)
            }
            Section("Built-In") {
                ForEach(EqualizerPreset.builtIn, id: \.name) { row($0) }
            }
            .listRowBackground(theme.surface)
        }
        .listSectionSpacing(.compact).scrollIndicators(.never).steadyBottom()
        .navigationTitle("Presets").navigationBarTitleDisplayMode(.inline)
        .pageBackground()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            Task {
                do {
                    let preset = try await HeadphoneCorrections.preset(from: result.get())
                    equalizer.add(preset)
                    equalizer.use(preset)
                } catch {
                    problem = HeadphoneCorrections.message(for: error)
                }
            }
        }
        .alert("Couldn’t Import Preset", isPresented: $problem.isPresent()) {
        } message: {
            Text(problem ?? "")
        }
    }

    private func row(_ preset: EqualizerPreset) -> some View {
        let isUsed = store.player.equalizer.preset == preset
        return Button {
            store.player.equalizer.use(preset)
        } label: {
            HStack(spacing: 14) {
                ResponseCurve(bands: preset.bands, limit: 10, steps: 60)
                    .stroke(
                        EqualizerColors.gradient, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 44, height: 24).accessibilityHidden(true)
                Text(preset.name)
                Spacer()
                if isUsed { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(theme.accent).accessibilityAddTraits(isUsed ? .isSelected : [])
    }
}

/// Searches AutoEq's collection. Picking a pair downloads its correction, saves it as a preset and plays with it.
private struct HeadphoneSearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var all: [MeasuredHeadphones]?
    @State private var found: [MeasuredHeadphones] = []
    /// What `found` was searched for.
    @State private var searched = ""
    @State private var failed = false
    @State private var loading: MeasuredHeadphones?
    @State private var problem: String?

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView {
                    Label("Couldn’t Load Headphones", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("Check your connection and try again.")
                } actions: {
                    Button("Try Again") { failed = false }
                }
            } else if all == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { await load() }
            } else if found.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                // New results start at the top.
                List(found, id: \.self) { row($0) }.listStyle(.plain).steadyBottom().id(searched)
            }
        }
        .navigationTitle("Headphones").navigationBarTitleDisplayMode(.inline)
        .pageBackground()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Brand and model")
        .autocorrectionDisabled()
        .task(id: query) {
            guard let all, query != searched else { return }
            // Wait for a pause in typing; a newer search cancels this one.
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            let matches = await HeadphoneCorrections.matching(query, in: all)
            guard !Task.isCancelled else { return }
            found = matches
            searched = query
        }
        .alert("Couldn’t Load Correction", isPresented: $problem.isPresent()) {
        } message: {
            Text(problem ?? "")
        }
    }

    private func load() async {
        do {
            let list = try await HeadphoneCorrections.all()
            let query = query
            found = await HeadphoneCorrections.matching(query, in: list)
            searched = query
            all = list
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func row(_ headphones: MeasuredHeadphones) -> some View {
        Button {
            guard loading == nil else { return }
            loading = headphones
            Task {
                defer { loading = nil }
                do {
                    let preset = try await HeadphoneCorrections.preset(for: headphones)
                    store.player.equalizer.add(preset)
                    store.player.equalizer.use(preset)
                    dismiss()
                } catch {
                    problem = HeadphoneCorrections.message(for: error)
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headphones.name)
                    Text("Measured by \(headphones.source)").font(.footnote).foregroundStyle(theme.secondary)
                }
                Spacer()
                if loading == headphones { ProgressView() }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(theme.accent).listRowBackground(Color.clear)
    }
}
