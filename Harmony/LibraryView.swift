import SwiftUI
import HarmonyCore

enum LibraryCategory: String {
    case albums, artists, songs
    var title: String { rawValue.capitalized }
}

/// The Library tab: links into the library, then the newest albums.
struct LibraryHomeView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                link("Albums", symbol: "square.stack") { LibraryView(category: .albums) }
                Divider().overlay(theme.border).padding(.leading, 48)
                link("Artists", symbol: "person.2") { LibraryView(category: .artists) }
                Divider().overlay(theme.border).padding(.leading, 48)
                link("Songs", symbol: "music.note") { LibraryView(category: .songs) }
                Divider().overlay(theme.border).padding(.leading, 48)
                link("Playlists", symbol: "music.note.list") { PlaylistsView() }
                Divider().overlay(theme.border).padding(.leading, 48)
                link("Favorites", symbol: "star") { FavoritesView() }
                Divider().overlay(theme.border)
                if !store.isLibraryLoaded {
                    // Shown only while a large library is read at launch.
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if store.recentAlbums.isEmpty {
                    LibraryEmptyState(
                        title: "No music yet", symbol: "music.note",
                        message: "Import songs from Files or link a music folder to start listening."
                    ).padding(.top, 40)
                } else {
                    Text("Recently Added").font(.title2.weight(.bold)).foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 28).padding(.bottom, 14)
                    AlbumGrid(albums: store.recentAlbums)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .scrollIndicators(.never)
        .navigationTitle("Library")
        .pageBackground()
    }

    private func link(_ title: String, symbol: String, @ViewBuilder destination: () -> some View) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title3).foregroundStyle(theme.secondary).frame(width: 32)
                Text(title).font(.title3).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondary)
            }
            .padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The full list of albums, artists or songs, opened from the Library tab.
struct LibraryView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    private var player: PlayerStore { store.player }
    let category: LibraryCategory
    private var albums: [Album] { store.albums }
    private var songs: [Song] { store.songs }
    private var isEmpty: Bool {
        switch category {
        case .albums: albums.isEmpty
        case .artists: store.artists.isEmpty
        case .songs: songs.isEmpty
        }
    }
    var body: some View {
        @Bindable var store = store
        Group {
            if isEmpty {
                emptyState
            } else {
                ScrollView {
                    content.padding(.horizontal, 16).padding(.vertical, 12)
                        .background { NativeScrollToTop().frame(width: 0, height: 0) }
                }
                .scrollIndicators(.never)
            }
        }
        .navigationTitle(category.title)
        .toolbar {
            // Sorting has nothing to act on in an empty library.
            if category == .albums && !isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort albums", selection: $store.albumOrder) {
                            ForEach(AlbumOrder.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Sort albums")
                }
            }
            if category == .songs && !isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Shuffle", systemImage: "shuffle") { player.shuffle(songs) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section("Sort by") {
                            Picker("Sort songs", selection: $store.songOrder) {
                                ForEach(SongSortOrder.allCases) { order in Text(order.title).tag(order) }
                            }
                        }
                        Section("Order") {
                            Picker("Sort direction", selection: $store.songSortReversed) {
                                Text(store.songOrder.forwardLabel).tag(false)
                                Text(store.songOrder.reverseLabel).tag(true)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }.accessibilityLabel("Sort songs")
                }
            }
        }
        .pageBackground()
    }

    @ViewBuilder private var content: some View {
        switch category {
        case .albums:
            AlbumGrid(albums: albums)
        case .artists:
            LazyVStack(spacing: 0) {
                ForEach(store.artists) { artist in
                    VStack(spacing: 0) {
                        NavigationLink {
                            ArtistDetailView(artist: artist)
                        } label: {
                            ArtistRow(artist: artist)
                        }.buttonStyle(.plain)
                        Divider().overlay(theme.border).padding(.leading, 74)
                    }
                }
            }
        case .songs:
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    VStack(spacing: 0) {
                        SongRow(song: song) { player.play(songs, at: index) }
                        Divider().overlay(theme.border).padding(.leading, 66)
                    }
                }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch category {
        case .albums:
            LibraryEmptyState(
                title: "No albums yet", symbol: "square.stack",
                message: "Import songs from Files and they’ll appear here, grouped by album.")
        case .artists:
            LibraryEmptyState(
                title: "No artists yet", symbol: "person.2",
                message: "Artists appear here once you import their music.")
        case .songs:
            LibraryEmptyState(
                title: "No songs yet", symbol: "music.note",
                message: "Import songs from Files to start listening.")
        }
    }
}

struct ArtistRow: View {
    let artist: Artist
    var body: some View {
        HStack(spacing: 10) {
            ArtistPortraitView(artist: artist, cornerRadius: 32, size: 192)
                .frame(width: 64, height: 64).clipShape(Circle())
            Text(artist.name).font(.headline).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
}
