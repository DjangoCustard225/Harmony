import SwiftUI
import HarmonyCore

/// Laid out like `AlbumDetailView`: cover card, heading, play buttons, numbered tracks.
struct PlaylistDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let playlistID: String
    @State private var renaming: Playlist?
    @State private var confirmingDelete = false
    @State private var addingSongs = false
    @State private var editing = false
    @State private var showingInfo = false

    private var playlist: Playlist? { store.playlist(playlistID) }

    var body: some View {
        if let playlist {
            content(playlist, entries: store.entries(in: playlist))
        } else {
            ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list").pageBackground()
        }
    }

    private func content(_ playlist: Playlist, entries: [PlaylistEntry]) -> some View {
        let songs = entries.map(\.song)
        return ArtworkPage(cover: .playlist(store.playlistCovers(songs))) { alignment in
            heading(playlist, alignment: alignment)
            PlaybackButtons(songs: songs, alignment: alignment) {
                FavoriteCircle(id: playlist.id, kind: .playlist)
            }
        } content: {
            if entries.isEmpty { emptyPlaylist } else { trackList(playlist, entries: entries) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { actions(playlist, songs: songs) }
        }
        .sheet(isPresented: $addingSongs) { PlaylistSongPicker(playlist: playlist) }
        .sheet(isPresented: $editing) { PlaylistEditor(playlistID: playlist.id) }
        .sheet(isPresented: $showingInfo) {
            CollectionInfoView(
                title: playlist.name, songs: songs,
                details: [
                    ("Created", playlist.created.formatted(date: .abbreviated, time: .omitted)),
                    ("Updated", playlist.modified.formatted(date: .abbreviated, time: .omitted)),
                ])
        }
        .playlistNameAlert(
            "Rename Playlist", item: $renaming, initialName: { $0.name }, confirmTitle: "Save"
        ) { playlist, name in
            store.renamePlaylist(playlist, to: name)
        }
        .confirmationDialog(
            "Delete “\(playlist.name)”?", isPresented: $confirmingDelete, titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) {
                store.deletePlaylist(playlist)
                dismiss()
            }
        } message: {
            Text("The songs stay in your library.")
        }
    }

    private func heading(_ playlist: Playlist, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 10) {
            Text(playlist.name).collectionTitle()
            Text("Updated \(Self.day(playlist.modified))")
                .collectionDetails()
        }.collectionHeading(alignment)
    }

    /// "Today", "Yesterday" or a weekday while it's recent, and then the date.
    private static func day(_ date: Date) -> String {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        return switch days {
        case 0: "Today"
        case 1: "Yesterday"
        case 2..<7: date.formatted(.dateTime.weekday(.wide))
        default: date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    private func trackList(_ playlist: Playlist, entries: [PlaylistEntry]) -> some View {
        let songs = entries.map(\.song)
        return LazyVStack(alignment: .leading, spacing: 0) {
            RowDivider()
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                VStack(alignment: .leading, spacing: 0) {
                    AlbumTrackRow(
                        song: entry.song, number: index + 1, showArtist: true,
                        removal: SongRemoval(title: "Remove from Playlist") {
                            store.removeFromPlaylist(playlist, at: IndexSet(integer: index), entries: entries)
                        }
                    ) {
                        store.player.play(songs, at: index)
                    }
                    RowDivider(inset: index == entries.count - 1 ? 0 : AlbumTrackRow.dividerInset)
                }
            }
            TrackListFooter(songs: songs)
        }
    }

    private func actions(_ playlist: Playlist, songs: [Song]) -> some View {
        Menu("Playlist actions", systemImage: "ellipsis") {
            SongCollectionActions(songs: songs)
            Section {
                Button("Playlist Info", systemImage: "info.circle") { showingInfo = true }
                Button("Add Songs", systemImage: "plus") { addingSongs = true }
                Button("Edit Order", systemImage: "arrow.up.arrow.down") { editing = true }
                    .disabled(songs.isEmpty)
                Button("Rename", systemImage: "pencil") { renaming = playlist }
                Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
    }

    private var emptyPlaylist: some View {
        ContentUnavailableView {
            Label("No Songs", systemImage: "music.note")
        } actions: {
            if !store.songs.isEmpty {
                Button("Add Songs", systemImage: "plus") { addingSongs = true }
                    .buttonStyle(.glass).controlSize(.large).padding(.top, 8)
            }
        }
    }
}

/// Reorders and removes playlist songs with list drag handles.
private struct PlaylistEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let playlistID: String

    var body: some View {
        NavigationStack {
            Group {
                if let playlist = store.playlist(playlistID) {
                    let entries = store.entries(in: playlist)
                    List {
                        ForEach(entries) { entry in
                            CompactSongLabel(song: entry.song, artwork: 40)
                                .listRowBackground(Color.clear)
                        }
                        .onDelete { store.removeFromPlaylist(playlist, at: $0, entries: entries) }
                        .onMove { store.movePlaylistSongs(playlist, from: $0, to: $1, entries: entries) }
                    }
                    .listStyle(.plain)
                    .environment(\.editMode, .constant(.active))
                    .navigationTitle(playlist.name)
                } else {
                    ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Picks library songs to append to a playlist, in the order they were tapped.
private struct PlaylistSongPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    @State private var query = ""
    @State private var selected: [String] = []
    /// Songs matching the search; nil without one. Earlier results stay up while a new search runs.
    @State private var found: [Song]?
    /// What `found` was searched for.
    @State private var searched = ""
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    @concurrent private static func matches(_ term: String, in songs: [Song]) async -> [Song] {
        songs.filter {
            $0.title.localizedStandardContains(term) || $0.artistName.localizedStandardContains(term)
                || ($0.album?.localizedStandardContains(term) ?? false)
        }
    }

    var body: some View {
        let results = term.isEmpty ? store.songs : found ?? store.songs
        NavigationStack {
            Group {
                if store.songs.isEmpty {
                    ContentUnavailableView("No Songs", systemImage: "music.note")
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    // New results start at the top.
                    List(results) { song in row(song) }.listStyle(.plain).keyboardCovers()
                        .id(term.isEmpty ? "" : searched)
                }
            }
            .pageBackground()
            .searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artists, Albums, Songs"
            )
            .task(id: term) {
                guard !term.isEmpty else {
                    found = nil
                    return
                }
                // Wait for a pause in typing; a newer search cancels this one.
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                let matches = await Self.matches(term, in: store.songs)
                guard !Task.isCancelled else { return }
                found = matches
                searched = term
            }
            .navigationTitle("Add to “\(playlist.name)”").navigationBarTitleDisplayMode(.inline)
            // A swipe down would lose the picked songs without a word.
            .interactiveDismissDisabled(!selected.isEmpty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "Add" : "Add \(selected.count.formatted())") {
                        let byID = Dictionary(store.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                        store.addToPlaylist(selected.compactMap { byID[$0] }, playlist)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
    }

    private func row(_ song: Song) -> some View {
        let isSelected = selected.contains(song.id)
        return Button {
            if isSelected { selected.removeAll { $0 == song.id } } else { selected.append(song.id) }
        } label: {
            HStack(spacing: 10) {
                CompactSongLabel(song: song)
                Spacer(minLength: 4)
                SelectionMark(isSelected: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
