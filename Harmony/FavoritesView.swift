import SwiftUI
import HarmonyCore

/// Starred albums, artists and playlists, most recently starred first.
struct FavoritesView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store

    var body: some View {
        let albums = store.favoriteAlbums
        let artists = store.favoriteArtists
        let playlists = store.favoritePlaylists
        Group {
            if albums.isEmpty && artists.isEmpty && playlists.isEmpty {
                ContentUnavailableView(
                    "No favorites yet", systemImage: "star",
                    description: Text("Tap the star on an album, artist or playlist to keep it here."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if !albums.isEmpty {
                            section("Albums") { AlbumGrid(albums: albums) }
                        }
                        if !artists.isEmpty {
                            section("Artists") {
                                LazyVStack(spacing: 0) {
                                    ForEach(artists) { artist in
                                        NavigationLink {
                                            ArtistDetailView(artist: artist)
                                        } label: {
                                            ArtistRow(artist: artist)
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        if !playlists.isEmpty {
                            section("Playlists") {
                                LazyVStack(spacing: 0) {
                                    ForEach(playlists) { playlist in
                                        NavigationLink {
                                            PlaylistDetailView(playlistID: playlist.id)
                                        } label: {
                                            PlaylistRow(playlist: playlist).frame(
                                                maxWidth: .infinity, alignment: .leading
                                            )
                                            .padding(.vertical, 4).contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background { NativeScrollToTop().frame(width: 0, height: 0) }
                }
                .scrollIndicators(.never)
            }
        }
        .navigationTitle("Favorites")
        .pageBackground()
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: title).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}
