import SwiftUI
import HarmonyCore

/// The Settings tab: how Harmony looks and plays, and library upkeep.
struct SettingsView: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        List {
            Section {
                NavigationLink {
                    PlaybackSettings()
                } label: {
                    CrossfadeLabel()
                }
                NavigationLink {
                    EqualizerView()
                } label: {
                    EqualizerLabel()
                }
                ReplayGainPicker()
            } header: {
                Text("Playback")
            } footer: {
                ReplayGainNote()
            }
            .listRowBackground(theme.surface)
            AppearanceSettings()
            #if SIRI
                SiriSettings()
            #endif
            LibrarySettings()
        }
        .scrollIndicators(.never).steadyBottom()
        .listSectionSpacing(.compact).navigationTitle("Settings").pageBackground()
    }
}

private struct CrossfadeLabel: View {
    @AppStorage(PlayerStore.crossfadeKey) private var isOn = false
    @AppStorage(PlayerStore.crossfadeSecondsKey) private var seconds = PlayerStore.defaultCrossfadeSeconds
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        LabeledContent {
            if isOn { Text("\(Int(seconds)) sec") }
        } label: {
            Label {
                Text("Crossfade")
            } icon: {
                CrossfadeIcon().scaleEffect(scale)
            }
        }
    }
}

private struct EqualizerLabel: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        LabeledContent {
            if store.player.equalizer.isOn { Text(store.player.equalizer.preset?.name ?? "Custom").lineLimit(1) }
        } label: {
            Label("Equalizer", systemImage: "slider.vertical.3")
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @AppStorage("appearance") private var appearance = AppearanceMode.dark
    @AppStorage(MotionArtworkStore.enabledKey) private var motionArtwork = true

    var body: some View {
        Section {
            Picker(selection: $appearance) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            } label: {
                Label("Theme", systemImage: "circle.lefthalf.filled")
            }
            .pickerStyle(.menu)
            Toggle("Animated Covers", systemImage: "play.square", isOn: $motionArtwork).tint(theme.switchTint)
                .onChange(of: motionArtwork) { store.player.refreshMotionArtwork() }
        } header: {
            Text("Appearance")
        } footer: {
            Text(
                "Shows moving album covers from Apple Music on album pages, in the player and on the Lock Screen."
            )
        }
        .listRowBackground(theme.surface)
    }
}

/// Evens out the volume between songs, by their ReplayGain tags or how loud Harmony measures them to be.
private struct ReplayGainPicker: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PlayerStore.replayGainKey) private var mode = ReplayGainMode.off

    var body: some View {
        Picker(selection: $mode) {
            ForEach(ReplayGainMode.allCases) { Text($0.title).tag($0) }
        } label: {
            Label("ReplayGain", systemImage: "speaker.wave.2")
        }
        .pickerStyle(.menu)
        .onChange(of: mode) {
            store.player.refreshReplayGain()
            store.player.measureLoudness()
        }
    }
}

private struct ReplayGainNote: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PlayerStore.replayGainKey) private var mode = ReplayGainMode.off

    var body: some View {
        if mode != .off, let progress = store.player.loudness.progress {
            Text("Measured \(progress.done.formatted()) of \(counted(progress.total, "song"))").monospacedDigit()
        } else {
            Text("ReplayGain evens out the volume, so every song or album plays about equally loud.")
        }
    }
}

private struct PlaybackSettings: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @AppStorage(PlayerStore.crossfadeKey) private var crossfade = false
    @AppStorage(PlayerStore.crossfadeSecondsKey) private var seconds = PlayerStore.defaultCrossfadeSeconds

    var body: some View {
        List {
            Section {
                Toggle("Crossfade", isOn: $crossfade.animation()).tint(theme.switchTint)
                    .onChange(of: crossfade) { store.player.refreshPreload() }
                if crossfade {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Length") {
                            Text("\(Int(seconds)) sec").monospacedDigit()
                        }
                        Slider(value: $seconds, in: PlayerStore.crossfadeRange, step: 1) {
                            Text("Length")
                        } minimumValueLabel: {
                            Text("1").font(.caption).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("12").font(.caption).foregroundStyle(.secondary)
                        }
                        .onChange(of: seconds) { store.player.refreshPreload() }
                        .accessibilityValue("\(Int(seconds)) seconds")
                    }
                }
            } footer: {
                Text("Fades the end of each song into the start of the next one.")
            }
            .listRowBackground(theme.surface)
        }
        .scrollIndicators(.never).steadyBottom()
        .navigationTitle("Crossfade").navigationBarTitleDisplayMode(.inline)
        .pageBackground()
    }
}

/// Importing, refreshing and tidying the library, and fetching artist info.
private struct LibrarySettings: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @AppStorage("artistDetailsEnabled") private var artistDetails = true

    var body: some View {
        Section {
            Button("Import Music", systemImage: "plus") { store.importMode = .files }
                .disabled(store.libraryBusy)
            TaskButton("Refresh Library", systemImage: "arrow.clockwise", busy: store.refreshingLibrary) {
                await store.refreshLibraryFromDisk()
            }
            TaskButton("Refresh Metadata", systemImage: "tag", busy: store.refreshingMetadata) {
                await store.refreshImportedMetadata(force: true)
            }
            NavigationLink {
                DuplicateReviewView()
            } label: {
                Label("Review Duplicates", systemImage: "square.on.square")
            }
            .disabled(store.libraryBusy)
            LibraryProgressRow()
            Toggle("Fetch Artist & Album Info", systemImage: "person.crop.circle", isOn: $artistDetails)
                .tint(theme.switchTint)
                .onChange(of: artistDetails) { if artistDetails { store.resumePreparingInfo() } }
        } header: {
            Text("Library")
        } footer: {
            Text(
                "Refresh Library looks for added and removed songs. Refresh Metadata reads the tags and covers of all songs again. Photos and descriptions come from Apple Music."
            )
        }
        .listRowBackground(theme.surface)
    }
}

/// A library action that runs for a while, with a spinner while it does.
private struct TaskButton: View {
    @Environment(AppStore.self) private var store
    let title: String
    let systemImage: String
    let busy: Bool
    let action: () async -> Void

    init(_ title: String, systemImage: String, busy: Bool, action: @escaping () async -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.busy = busy
        self.action = action
    }

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                if busy { ProgressView() }
            }
        }
        .disabled(store.libraryBusy)
    }
}

/// What an import or library refresh is doing, shown while one runs.
struct LibraryProgressRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    var body: some View {
        if store.showsLibraryProgress {
            HStack {
                ProgressView()
                Text(store.importProgress).foregroundStyle(theme.secondary)
            }
        }
    }
}
