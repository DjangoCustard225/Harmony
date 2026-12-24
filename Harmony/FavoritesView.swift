import HarmonyCore
import SwiftUI

/// Starred songs, albums, artists and playlists, one kind at a time.
struct FavoritesView: View {
    private enum Kind: String, CaseIterable, Identifiable {
        case songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists"
        var id: Self { self }
    }

    private enum Order: String, CaseIterable, Identifiable {
        case recent, title, artist
        var id: Self { self }
        var title: String {
            switch self {
            case .recent: "Recently Added"
            case .title: "Title"
            case .artist: "Artist"
            }
        }
    }

    @Environment(AppStore.self) private var store
    @AppStorage("favoritesOrder") private var order = Order.recent
    @AppStorage("favoritesKind") private var kind = Kind.songs

    var body: some View {
        // Only the list on screen is sorted.
        let songs = kind == .songs ? sort(store.favoriteSongs) { ($0.title, $0.artistName) } : []
        let albums = kind == .albums ? sort(store.favoriteAlbums) { ($0.name, $0.artistName) } : []
        let artists = kind == .artists ? sort(store.favoriteArtists) { ($0.name, $0.name) } : []
        let playlists = kind == .playlists ? sort(store.favoritePlaylists) { ($0.name, "") } : []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Favorites", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if !store.isLibraryLoaded {
                    LibraryLoadingIndicator().frame(maxWidth: .infinity).padding(16)
                } else if songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty {
                    ContentUnavailableView(
                        "No favorite \(kind.rawValue.lowercased())", systemImage: "star",
                        description: Text("Use Add to Favorites in a menu to keep them here."))
                } else {
                    switch kind {
                    case .songs: SongList(songs: songs)
                    case .albums: AlbumGrid(albums: albums)
                    case .artists: ArtistList(artists: artists)
                    case .playlists: list(playlists)
                    }
                }
            }
            .scrollPageContent()
        }
        .navigationTitle("Favorites")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !songs.isEmpty {
                        Section {
                            Button("Play", systemImage: "play.fill") { store.player.play(songs) }
                            Button("Shuffle", systemImage: "shuffle") { store.player.shuffle(songs) }
                        }.disabled(!songs.contains { store.isDownloaded($0.id) })
                    }
                    Section("Sort By") {
                        Picker("Sort By", selection: $order) {
                            ForEach(Order.allCases) { Text($0.title).tag($0) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }.accessibilityLabel("Favorites options")
            }
        }
        .pageBackground()
    }

    private func list(_ playlists: [Playlist]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(playlists) { playlist in
                VStack(spacing: 0) {
                    NavigationLink(value: LibraryPage.playlist(playlist)) {
                        PlaylistRow(playlist: playlist).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    RowDivider(inset: 68)
                }
            }
        }
    }

    /// Orders a list, given with the latest favorite first. `fields` gives each item's title and artist.
    private func sort<Item>(_ items: [Item], fields: (Item) -> (String, String)) -> [Item] {
        guard order != .recent else { return items }
        return items.map { ($0, fields($0)) }.sorted { lhs, rhs in
            let a = lhs.1, b = rhs.1
            if order == .artist, a.1 != b.1 { return a.1.localizedStandardCompare(b.1) == .orderedAscending }
            return a.0.localizedStandardCompare(b.0) == .orderedAscending
        }.map(\.0)
    }
}
