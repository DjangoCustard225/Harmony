import HarmonyCore
import SwiftUI

/// Every genre in the library, by name.
struct GenresView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let genres = store.genres.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        Group {
            if store.songs.isEmpty {
                LibraryEmptyState(title: "No genres yet", symbol: "guitars")
            } else if genres.isEmpty {
                ContentUnavailableView("No genres", systemImage: "guitars")
            } else {
                ScrollView { GenreTiles(genres: genres).scrollPageContent() }.steadyBottom()
            }
        }
        .navigationTitle("Genres")
        .pageBackground()
    }
}

/// The albums in one genre.
struct GenreAlbumsView: View {
    @Environment(AppStore.self) private var store
    let genre: String

    var body: some View {
        let albums = store.genres.first { $0.name == genre }?.albumIDs.compactMap { store.album($0) } ?? []
        ScrollView {
            Group {
                if albums.isEmpty {
                    ContentUnavailableView("No albums in \(genre)", systemImage: "square.stack")
                } else {
                    AlbumGrid(albums: albums)
                }
            }
            .scrollPageContent()
        }
        .steadyBottom()
        .navigationTitle(genre)
        .pageBackground()
    }
}
