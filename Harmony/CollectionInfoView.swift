import SwiftUI
import HarmonyCore

/// The round star beside the Play button, which adds an album, artist or playlist to Favorites.
struct FavoriteButton: View {
    @Environment(AppStore.self) private var store
    let id: String
    let kind: Favorites.Kind
    var body: some View {
        let favorite = store.isFavorite(id, as: kind)
        Button {
            store.toggleFavorite(id, as: kind)
        } label: {
            GlassCircle(symbol: favorite ? "star.fill" : "star")
                .contentTransition(.symbolEffect(.replace))
        }
        .sensoryFeedback(.selection, trigger: favorite)
        .accessibilityLabel("Favorite")
        .accessibilityValue(favorite ? "On" : "Off")
    }
}

/// Details about a group of songs: the given rows, then totals worked out from the songs' files.
struct CollectionInfoView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let title: String
    let songs: [Song]
    /// Rows shown first, such as the artist or the date a playlist was made. Empty values are skipped.
    var details: [(label: String, value: String?)] = []

    var body: some View {
        let tracks = songs.compactMap { store.track($0.id) }
        NavigationStack {
            List {
                Section {
                    ForEach(Array(details.enumerated()), id: \.offset) { _, row in field(row.label, row.value) }
                    field("Songs", String(songs.count))
                    field("Duration", TimeLabel.duration(songs.reduce(0) { $0 + ($1.duration ?? 0) }))
                }
                .listRowBackground(theme.surface)
                if !tracks.isEmpty {
                    Section("Files") {
                        field("Format", Self.formats(tracks))
                        field("Quality", Self.quality(tracks))
                        field("Size", Self.size(tracks))
                        field("Added", Self.added(tracks))
                        field("Location", location(tracks))
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .scrollIndicators(.never)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
        }
        // One full-height detent: iOS draws smaller sheets inset and scaled, so dragging between
        // sizes visibly resizes the text.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
        }
    }

    /// "FLAC" or "FLAC, MP3".
    private static func formats(_ tracks: [LocalTrack]) -> String {
        var seen = Set<String>()
        return tracks.compactMap { $0.song.suffix?.uppercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ", ")
    }

    /// "24-bit / 96 kHz" when every file shares it; otherwise nothing, since a range says little.
    private static func quality(_ tracks: [LocalTrack]) -> String? {
        let rates = Set(tracks.map { $0.metadata?.sampleRate })
        let depths = Set(tracks.map { $0.metadata?.bitsPerSample })
        guard rates.count == 1, let rate = rates.first ?? nil, rate > 0 else { return nil }
        let kilohertz = (Double(rate) / 1000).formatted(.number.precision(.fractionLength(0...1)))
        guard depths.count == 1, let depth = depths.first ?? nil, depth > 0 else { return "\(kilohertz) kHz" }
        return "\(depth)-bit / \(kilohertz) kHz"
    }

    private static func size(_ tracks: [LocalTrack]) -> String? {
        let bytes = tracks.reduce(Int64(0)) { $0 + ($1.metadata?.fileSize ?? $1.fingerprint?.size ?? 0) }
        return bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil
    }

    /// When the songs were added, as one date or a range.
    private static func added(_ tracks: [LocalTrack]) -> String? {
        guard let first = tracks.map(\.added).min(), let last = tracks.map(\.added).max() else { return nil }
        let start = first.formatted(date: .abbreviated, time: .omitted)
        let end = last.formatted(date: .abbreviated, time: .omitted)
        return start == end ? start : "\(start) – \(end)"
    }

    /// "Harmony" for imported copies, or the linked folders the files are in.
    private func location(_ tracks: [LocalTrack]) -> String {
        var seen = Set<String>()
        return tracks.map { track in
            track.folderID.map { id in store.linkedFolders.first { $0.id == id }?.name ?? "Linked folder" }
                ?? "Harmony"
        }
        .filter { seen.insert($0).inserted }
        .joined(separator: ", ")
    }
}
