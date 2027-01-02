import SwiftUI
import HarmonyCore

/// How the Playlists page lists playlists.
enum PlaylistOrder: String, CaseIterable, Identifiable {
    case newest, name
    var id: Self { self }
    var title: String {
        switch self {
        case .newest: "Recently Added"
        case .name: "A–Z"
        }
    }
}

struct PlaylistsView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @AppStorage("playlistOrder") private var order = PlaylistOrder.newest
    @State private var renaming: Playlist?
    @State private var deleting: Playlist?

    private var playlists: [Playlist] {
        switch order {
        case .newest: store.playlists.reversed()
        case .name: store.playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        Group {
            if store.library == nil {
                // Shows the "Library unavailable" state.
                LibraryEmptyState(title: "No Playlists", symbol: "music.note.list")
            } else if playlists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "music.note.list")
                } description: {
                    Text("Playlists you make appear here.")
                } actions: {
                    Button("New Playlist", systemImage: "plus") { store.newPlaylistRequest = [] }
                        .buttonStyle(.glass).controlSize(.large).padding(.top, 8)
                    if store.songs.isEmpty { ImportMusicButton() }
                }
            } else {
                list
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
            if store.library != nil && !playlists.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort playlists", selection: $order) {
                            ForEach(PlaylistOrder.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Sort playlists")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Playlist", systemImage: "plus") { store.newPlaylistRequest = [] }
                }
            }
        }
        .pageBackground()
        .playlistNameAlert(
            "Rename Playlist", item: $renaming, initialName: { $0.name }, confirmTitle: "Save"
        ) { playlist, name in
            store.renamePlaylist(playlist, to: name)
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: $deleting.isPresent(),
            titleVisibility: .visible, presenting: deleting
        ) { playlist in
            Button("Delete Playlist", role: .destructive) { store.deletePlaylist(playlist) }
        } message: { _ in
            Text("The songs stay in your library.")
        }
    }

    private var list: some View {
        List {
            ForEach(playlists) { playlist in
                NavigationLink(value: LibraryPage.playlist(playlist)) {
                    PlaylistRow(playlist: playlist)
                }
                .navigationLinkIndicatorVisibility(.hidden).listRowBackground(Color.clear)
                .listRowSeparator(playlist.id == playlists.first?.id ? .hidden : .automatic, edges: .top)
                .artworkMenu(inList: true) {
                    PlaylistMenuItems(playlist: playlist)
                    Section {
                        Button("Rename", systemImage: "pencil") { renaming = playlist }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = playlist }
                    }
                } preview: {
                    PlaylistPreview(playlist: playlist)
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = playlist }
                }
            }
        }
        .listStyle(.plain).steadyBottom()
    }
}

/// A view of its own, so a playlist's menu is only made once it opens, not for every row.
struct PlaylistMenuItems: View {
    @Environment(AppStore.self) private var store
    let playlist: Playlist
    var body: some View {
        GoToButton(title: "Go to Playlist", page: .playlist(playlist))
        SongCollectionActions(songs: store.songs(in: playlist))
        FavoriteButton(id: playlist.id, kind: .playlist)
    }
}

struct PlaylistRow: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    let playlist: Playlist
    var body: some View {
        let songs = store.songs(in: playlist)
        HStack(spacing: 12) {
            ArtworkMosaic(ids: store.playlistCovers(songs), tileSize: 192).frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: Theme.artworkCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.artworkCornerRadius, style: .continuous)
                        .strokeBorder(theme.border)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name).font(.rowTitle).foregroundStyle(.primary).lineLimit(2)
                Text(SongSummary.text(songs)).font(.rowDetail).foregroundStyle(theme.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Naming prompts

extension View {
    /// Asks for a playlist name while `item` is set; the field starts with `initialName(item)`.
    func playlistNameAlert<Item>(
        _ title: String, item: Binding<Item?>, initialName: @escaping (Item) -> String, confirmTitle: String,
        action: @escaping (Item, String) -> Void
    ) -> some View {
        modifier(
            PlaylistNameAlert(
                title: title, item: item, initialName: initialName, confirmTitle: confirmTitle, action: action))
    }
}

private struct PlaylistNameAlert<Item>: ViewModifier {
    let title: String
    @Binding var item: Item?
    let initialName: (Item) -> String
    let confirmTitle: String
    let action: (Item, String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: $item.isPresent()) {
                TextField("Playlist Name", text: $name).textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) { item = nil }
                Button(confirmTitle) {
                    if let item { action(item, name) }
                    item = nil
                }
            }
            .onChange(of: item != nil, initial: true) { _, isSet in
                if isSet, let item { name = initialName(item) }
            }
    }
}

extension Binding {
    /// True while the optional holds a value; setting false clears it. For alerts and dialogs.
    func isPresent<Wrapped>() -> Binding<Bool> where Value == Wrapped? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}
