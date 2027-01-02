import SwiftUI
import HarmonyCore

struct TrackInfoView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    let song: Song
    @State private var editing = false
    private var track: LocalTrack? { store.track(song.id) }
    var body: some View {
        List {
            if let track {
                Section("Song") {
                    InfoRow("Title", track.song.title)
                    InfoRow("Artist", track.song.artist)
                    InfoRow("Album Artist", track.song.albumArtist)
                    InfoRow("Album", track.song.album)
                    InfoRow("Genre", track.genre)
                    InfoRow("Year", track.year.map(String.init))
                    InfoRow("Track Number", track.song.track.map(String.init))
                    InfoRow("Disc Number", track.song.discNumber.map(String.init))
                    InfoRow("File Name", track.originalFilename ?? track.filename)
                    if let location = store.library?.location(of: track), !location.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Location")
                            Text(location).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }.listRowBackground(theme.surface)
                if let metadata = track.metadata {
                    Section("Audio") {
                        InfoRow("Format", track.song.suffix?.uppercased())
                        InfoRow("Duration", metadata.duration.map(TimeLabel.clock))
                        InfoRow("Sample Rate", metadata.sampleRate.map(CollectionInfoView.kilohertz))
                        InfoRow(
                            "Channels", metadata.channels.map { $0 == 1 ? "Mono" : $0 == 2 ? "Stereo" : String($0) })
                        InfoRow("Bit Depth", metadata.bitsPerSample.map { "\($0)-bit" })
                        InfoRow("ReplayGain", replayGain(track, metadata))
                        InfoRow(
                            "File Size",
                            metadata.fileSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) })
                    }.listRowBackground(theme.surface)
                }
            } else {
                ContentUnavailableView("Song Removed", systemImage: "music.note")
            }
        }
        .scrollIndicators(.never).steadyBottom()
        .navigationTitle("Song Info").navigationBarTitleDisplayMode(.inline).pageBackground()
        .toolbar {
            if track != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") { editing = true }.disabled(store.libraryBusy)
                }
            }
        }
        .sheet(isPresented: $editing) {
            if let track { TrackEditView(track: track) }
        }
    }
    /// "−7.4 dB", with a real minus sign.
    private func decibels(_ gain: Double) -> String {
        gain.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
            .replacingOccurrences(of: "-", with: "\u{2212}") + " dB"
    }
    private func replayGain(_ track: LocalTrack, _ metadata: TrackMetadata) -> String? {
        if let tag = ReplayGain(metadata).song { return decibels(tag) }
        return store.player.loudness.gain(of: track)?.song.map { "\(decibels($0)) (measured)" }
    }
}

/// Edits a track's tags inside Harmony. The audio file keeps its own tags.
private struct TrackEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let track: LocalTrack
    @State private var fields: TrackFields
    @State private var trackNumber = ""
    @State private var disc = ""
    @State private var year = ""

    init(track: LocalTrack) {
        self.track = track
        let fields = track.fields
        _fields = State(initialValue: fields)
        _trackNumber = State(initialValue: fields.track.map(String.init) ?? "")
        _disc = State(initialValue: fields.disc.map(String.init) ?? "")
        _year = State(initialValue: fields.year.map(String.init) ?? "")
    }

    private var edited: TrackFields {
        var value = fields
        value.track = Int(trackNumber.trimmingCharacters(in: .whitespaces))
        value.disc = Int(disc.trimmingCharacters(in: .whitespaces))
        value.year = Int(year.trimmingCharacters(in: .whitespaces))
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    text("Title", $fields.title, placeholder: track.tagFields.title)
                    text("Artist", $fields.artist)
                    text("Album Artist", $fields.albumArtist)
                    text("Album", $fields.album)
                    text("Genre", $fields.genre)
                }.listRowBackground(theme.surface)
                Section {
                    number("Year", $year)
                    number("Track Number", $trackNumber)
                    number("Disc Number", $disc)
                }.listRowBackground(theme.surface)
                if track.edits != nil || edited != track.tagFields {
                    Section {
                        Button("Restore File Tags", systemImage: "arrow.uturn.backward", role: .destructive) {
                            let tags = track.tagFields
                            fields = tags
                            trackNumber = tags.track.map(String.init) ?? ""
                            disc = tags.disc.map(String.init) ?? ""
                            year = tags.year.map(String.init) ?? ""
                        }
                    }.listRowBackground(theme.surface)
                }
            }
            // The number pad has no key that closes it.
            .scrollIndicators(.never).scrollDismissesKeyboard(.immediately)
            .scrollContentBackground(.hidden)
            .navigationTitle("Edit Song").navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            // A swipe down would lose the changes without a word.
            .interactiveDismissDisabled(edited != track.fields)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if store.editTrack(track.id, fields: edited) { dismiss() }
                    }
                    .disabled(edited == track.fields)
                }
            }
        }
    }

    private func text(_ label: String, _ value: Binding<String>, placeholder: String = "") -> some View {
        LabeledContent(label) {
            TextField(label, text: value, prompt: Text(placeholder.isEmpty ? "None" : placeholder))
                // Names aren't in the dictionary.
                .textInputAutocapitalization(.words).autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
        }
    }

    private func number(_ label: String, _ value: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: value, prompt: Text("None")).keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .onChange(of: value.wrappedValue) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(label == "Year" ? 4 : 3))
                    if digits != new { value.wrappedValue = digits }
                }
        }
    }
}
