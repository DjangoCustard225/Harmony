import HarmonyCore
import SwiftUI

/// Every genre in the library, with how many albums each has.
struct GenresView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store

    var body: some View {
        let genres = store.genres.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        Group {
            if store.songs.isEmpty {
                LibraryEmptyState(title: "No genres yet", symbol: "guitars")
            } else if genres.isEmpty {
                ContentUnavailableView("No genres", systemImage: "guitars")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(genres) { genre in
                            NavigationLink(value: LibraryPage.genre(genre.name)) {
                                HStack {
                                    Text(genre.name).font(.body).foregroundStyle(.primary).lineLimit(1)
                                    Spacer()
                                    Text(counted(genre.albumIDs.count, "album")).font(.subheadline)
                                        .foregroundStyle(theme.secondary)
                                }
                                .padding(.vertical, 14).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            RowDivider()
                        }
                    }
                    .scrollPageContent()
                }
                .steadyBottom()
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
