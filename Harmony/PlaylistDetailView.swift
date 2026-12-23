import SwiftUI
import HarmonyCore

/// Laid out like `AlbumDetailView`: full-bleed cover, centered heading, play buttons, numbered tracks.
struct PlaylistDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.wideLayout) private var wide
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
            ContentUnavailableView("Playlist deleted", systemImage: "music.note.list").pageBackground()
        }
    }

    private func content(_ playlist: Playlist, entries: [PlaylistEntry]) -> some View {
        let songs = entries.map(\.song)
        return ScrollView {
            VStack(spacing: 0) {
                CollectionHeader {
                    CoverHeaderView(id: nil, mosaic: store.playlistCovers(songs), card: true)
                } details: { alignment in
                    heading(playlist, alignment: alignment)
                    PlaybackButtons(songs: songs, alignment: alignment) {
                        FavoriteButton(id: playlist.id, kind: .playlist)
                    }
                } compact: {
                    CoverHeaderView(id: nil, mosaic: store.playlistCovers(songs))
                }
                Group {
                    if entries.isEmpty { emptyPlaylist } else { trackList(playlist, entries: entries) }
                }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 28)
            }.frame(maxWidth: wide ? 1000 : 640).frame(maxWidth: .infinity)
                .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .scrollIndicators(.never)
        .modifier(CoverPageBackground(id: store.playlistCovers(songs).first))
        .artworkPage()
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
            Text(playlist.name).font(alignment == .leading ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text("Updated \(playlist.modified.formatted(date: .abbreviated, time: .omitted))")
                .font(.footnote.weight(.semibold)).foregroundStyle(.primary.opacity(0.6))
        }.collectionHeading(alignment)
    }

    private func trackList(_ playlist: Playlist, entries: [PlaylistEntry]) -> some View {
        let songs = entries.map(\.song)
        return LazyVStack(alignment: .leading, spacing: 0) {
            Divider().overlay(theme.border)
            ForEach(Array(entries.enumerated()), id: \.element.position) { index, entry in
                VStack(alignment: .leading, spacing: 0) {
                    AlbumTrackRow(
                        song: entry.song, number: index + 1, showArtist: true,
                        removal: SongRemoval(title: "Remove from Playlist") {
                            store.removeFromPlaylist(playlist, at: IndexSet(integer: index), entries: entries)
                        }
                    ) {
                        store.player.play(songs, at: index)
                    }
                    Divider().overlay(theme.border).padding(.leading, 38)
                }
            }
            Text(SongSummary.text(songs)).font(.caption).foregroundStyle(theme.secondary).padding(.top, 20)
        }
    }

    private func actions(_ playlist: Playlist, songs: [Song]) -> some View {
        Menu {
            SongCollectionActions(songs: songs)
            Section {
                Button("Playlist Info", systemImage: "info.circle") { showingInfo = true }
                Button("Add Songs", systemImage: "plus") { addingSongs = true }
                Button("Edit Order", systemImage: "arrow.up.arrow.down") { editing = true }
                    .disabled(songs.isEmpty)
                Button("Rename", systemImage: "pencil") { renaming = playlist }
                Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(.primary)
        }
        .accessibilityLabel("Playlist actions")
    }

    private var emptyPlaylist: some View {
        ContentUnavailableView {
            Label("No songs yet", systemImage: "music.note")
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
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let playlistID: String

    var body: some View {
        NavigationStack {
            Group {
                if let playlist = store.playlist(playlistID) {
                    let entries = store.entries(in: playlist)
                    List {
                        ForEach(entries, id: \.position) { entry in
                            HStack(spacing: 10) {
                                ArtworkView(id: entry.song.coverArt, size: 192).frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.song.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Text(entry.song.artistName).font(.caption).foregroundStyle(theme.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                        .onDelete { store.removeFromPlaylist(playlist, at: $0, entries: entries) }
                        .onMove { store.movePlaylistSongs(playlist, from: $0, to: $1, entries: entries) }
                    }
                    .scrollIndicators(.never)
                    .listStyle(.plain)
                    .environment(\.editMode, .constant(.active))
                    .navigationTitle(playlist.name)
                } else {
                    ContentUnavailableView("Playlist deleted", systemImage: "music.note.list")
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
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    @State private var query = ""
    @State private var selected: [String] = []

    private var results: [Song] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return store.songs }
        return store.songs.filter {
            $0.title.localizedStandardContains(term) || $0.artistName.localizedStandardContains(term)
                || ($0.album?.localizedStandardContains(term) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.songs.isEmpty {
                    ContentUnavailableView("No songs yet", systemImage: "music.note")
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(results) { song in row(song) }.scrollIndicators(.never).listStyle(.plain)
                }
            }
            .searchable(text: $query, prompt: "Songs, artists, albums")
            .navigationTitle("Add to “\(playlist.name)”").navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "Add" : "Add \(selected.count)") {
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
                ArtworkView(id: song.coverArt, size: 192).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(isSelected ? theme.accent : theme.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
