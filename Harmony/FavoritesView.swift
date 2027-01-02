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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("favoritesOrder") private var order = Order.recent
    @AppStorage("favoritesKind") private var kind = Kind.songs
    /// Sorted once when the favorites or the order change, rather than with every update of the page.
    @State private var sorted: Lists?

    private struct Lists: Sendable {
        var songs: [Song] = [], albums: [Album] = [], artists: [Artist] = [], playlists: [Playlist] = []
    }

    /// What the sorted lists depend on.
    private struct Source: Equatable {
        let favorites: Favorites, playlists: [Playlist], library: Int, loaded: Bool, order: Order
    }

    /// The favorites as the library has them now, the latest first.
    private var latest: Lists {
        Lists(
            songs: store.favoriteSongs, albums: store.favoriteAlbums, artists: store.favoriteArtists,
            playlists: store.favoritePlaylists)
    }

    var body: some View {
        // The latest first needs no sorting, so it shows with the page's first frame.
        let lists = sorted ?? (order == .recent ? latest : nil)
        let songs = kind == .songs ? lists?.songs ?? [] : []
        let albums = kind == .albums ? lists?.albums ?? [] : []
        let artists = kind == .artists ? lists?.artists ?? [] : []
        let playlists = kind == .playlists ? lists?.playlists ?? [] : []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !store.isLibraryLoaded || lists == nil {
                    LibraryLoadingIndicator().frame(maxWidth: .infinity).padding(16)
                } else if songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty {
                    ContentUnavailableView(
                        "No Favorite \(kind.rawValue)", systemImage: "star",
                        description: Text("Touch and hold anything in your library, then tap Add to Favorites."))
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
        // Each kind starts at the top. A shorter list would be blank where a longer one was scrolled to.
        .steadyBottom().id(kind)
        .safeAreaBar(edge: .top) {
            GlassPicker(title: "Favorites", options: Kind.allCases, selection: $kind, label: \.rawValue)
                .padding(.horizontal, sizeClass == .regular ? 20 : 16).padding(.vertical, 6)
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
        .task(
            id: Source(
                favorites: store.favorites, playlists: store.playlists, library: store.catalogRevision,
                loaded: store.isLibraryLoaded, order: order)
        ) {
            let lists = await Self.sort(latest, by: order)
            if !Task.isCancelled { sorted = lists }
        }
    }

    private func list(_ playlists: [Playlist]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(playlists) { playlist in
                VStack(spacing: 0) {
                    NavigationLink(value: LibraryPage.playlist(playlist)) {
                        PlaylistRow(playlist: playlist).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(CardButtonStyle(dims: false))
                    .artworkMenu {
                        PlaylistMenuItems(playlist: playlist)
                    } preview: {
                        PlaylistPreview(playlist: playlist)
                    }
                    RowDivider(inset: 68)
                }
            }
        }
    }

    /// Comparing names takes a while in a long list, so it's done off the main thread.
    @concurrent private static func sort(_ lists: Lists, by order: Order) async -> Lists {
        guard order != .recent else { return lists }
        return Lists(
            songs: sort(lists.songs, by: order) { ($0.title, $0.artistName) },
            albums: sort(lists.albums, by: order) { ($0.name, $0.artistName) },
            artists: sort(lists.artists, by: order) { ($0.name, $0.name) },
            playlists: sort(lists.playlists, by: order) { ($0.name, "") })
    }

    /// Orders a list by title or artist. `fields` gives each item's title and artist.
    private nonisolated static func sort<Item>(
        _ items: [Item], by order: Order, fields: (Item) -> (String, String)
    ) -> [Item] {
        items.map { ($0, fields($0)) }.sorted { lhs, rhs in
            let a = lhs.1, b = rhs.1
            if order == .artist, a.1 != b.1 { return a.1.localizedStandardCompare(b.1) == .orderedAscending }
            return a.0.localizedStandardCompare(b.0) == .orderedAscending
        }.map(\.0)
    }
}
