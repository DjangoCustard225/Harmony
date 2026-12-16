import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @AppStorage("artistDetailsEnabled") private var artistDetails = true
    @AppStorage("appearance") private var appearance = AppearanceMode.dark
    @AppStorage(PlayerStore.gaplessKey) private var gapless = true
    @AppStorage(PlayerStore.crossfadeKey) private var crossfade = false
    @AppStorage(PlayerStore.crossfadeSecondsKey) private var crossfadeSeconds = 6.0

    var body: some View {
        List {
            Section("Music") {
                Button("Import music", systemImage: "plus") {
                    store.importMode = .files
                }
                .disabled(store.libraryBusy)
                Button {
                    Task { await store.refreshLibraryFromDisk() }
                } label: {
                    HStack {
                        Label("Refresh library", systemImage: "arrow.clockwise")
                        Spacer()
                        if store.refreshingLibrary { ProgressView() }
                    }
                }.disabled(store.libraryBusy)
                Button {
                    Task { await store.refreshImportedMetadata(force: true) }
                } label: {
                    HStack {
                        Label("Refresh metadata", systemImage: "arrow.clockwise")
                        Spacer()
                        if store.refreshingMetadata { ProgressView() }
                    }
                }.disabled(store.libraryBusy)
                NavigationLink {
                    MusicFoldersView()
                } label: {
                    Label("Music folders", systemImage: "folder")
                }
                NavigationLink {
                    DuplicateReviewView()
                } label: {
                    Label("Review duplicates", systemImage: "square.on.square")
                }.disabled(store.libraryBusy)
                LibraryProgressRow()
            }.listRowBackground(theme.surface)

            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }.listRowBackground(theme.surface)

            Section {
                Toggle("Gapless playback", isOn: $gapless).tint(theme.switchTint)
                    .onChange(of: gapless) { store.player.refreshPreload() }
                Toggle("Crossfade", isOn: $crossfade.animation()).tint(theme.switchTint)
                    .onChange(of: crossfade) { store.player.refreshPreload() }
                if crossfade {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Crossfade length")
                            Spacer()
                            Text("\(Int(crossfadeSeconds)) s").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $crossfadeSeconds, in: PlayerStore.crossfadeRange, step: 1) {
                            Text("Crossfade length")
                        } minimumValueLabel: {
                            Text("1 s").font(.caption).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("12 s").font(.caption).foregroundStyle(.secondary)
                        }
                        .onChange(of: crossfadeSeconds) { store.player.refreshPreload() }
                        .accessibilityValue("\(Int(crossfadeSeconds)) seconds")
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text(
                    "Gapless starts the next song the moment the current one ends. Crossfade blends songs into each other; the next track of the same album still follows on without a fade."
                )
            }.listRowBackground(theme.surface)

            Section {
                Toggle("Fetch artist info", isOn: $artistDetails).tint(theme.switchTint)
            }.listRowBackground(theme.surface)
        }
        .scrollIndicators(.never)
        .listSectionSpacing(.compact).navigationTitle("Settings").pageBackground()
    }
}

/// What an import or library refresh is doing, shown while one runs.
struct LibraryProgressRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    var body: some View {
        if store.importing || store.refreshingLibrary {
            HStack {
                ProgressView()
                Text(store.importProgress).foregroundStyle(theme.secondary)
            }
        }
    }
}
