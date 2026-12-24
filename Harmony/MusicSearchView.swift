import SwiftUI
import HarmonyCore

struct MusicSearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var art = GenreArt()
    @Binding var query: String
    @State private var results = SearchResults()
    @State private var filter = SearchFilter.all
    /// True while typing pauses before a search; earlier results stay up meanwhile.
    @State private var searching = false
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private enum SearchFilter: String, CaseIterable {
        case all = "All", albums = "Albums", artists = "Artists", songs = "Songs"
    }

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if store.songs.isEmpty {
                LibraryEmptyState(title: "Nothing to search", symbol: "magnifyingglass")
            } else if term.isEmpty, !store.genres.isEmpty {
                ScrollView { GenreTiles(genres: store.genres, art: art).scrollPageContent() }
            } else if term.isEmpty {
                ContentUnavailableView(
                    "Search your library", systemImage: "magnifyingglass",
                    description: Text("Find albums, artists, and songs."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Picker("Search filter", selection: $filter) {
                            ForEach(SearchFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        if !visibleResultsEmpty {
                            resultContent
                        } else if searching {
                            ProgressView().accessibilityLabel("Searching").frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        } else {
                            ContentUnavailableView.search(text: term).padding(.top, 24)
                        }
                    }.scrollPageContent(vertical: 16)
                }
            }
        }
        .navigationTitle("Search").navigationBarTitleDisplayMode(.large).pageBackground()
        .searchable(
            text: $query, isPresented: $navigation.searching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Artists, Albums, Songs"
        )
        .searchFocused($focused)
        .task(id: navigation.searchRequested) {
            guard navigation.searchRequested else { return }
            // The field can only take the cursor once its tab is on screen.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            navigation.searching = true
            focused = true
            navigation.searchRequested = false
        }
        // Searching again after a library change drops removed songs from the results.
        .task(id: "\(store.sessionID):\(term)") {
            guard !term.isEmpty else {
                results = SearchResults()
                searching = false
                return
            }
            searching = true
            // Wait for a pause in typing; a newer query cancels this one and owns the state.
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            let found = await store.search(term)
            guard !Task.isCancelled else { return }
            results = found
            searching = false
        }
    }

    private var visibleResultsEmpty: Bool {
        switch filter {
        case .all: results.isEmpty
        case .albums: results.albums.isEmpty
        case .artists: results.artists.isEmpty
        case .songs: results.songs.isEmpty
        }
    }
    @ViewBuilder private var resultContent: some View {
        if (filter == .all || filter == .albums) && !results.albums.isEmpty {
            if filter == .all { SectionTitle(title: "Albums") }
            AlbumGrid(albums: results.albums)
        }
        if (filter == .all || filter == .artists) && !results.artists.isEmpty {
            if filter == .all { SectionTitle(title: "Artists") }
            ArtistList(artists: results.artists, divided: false)
        }
        if (filter == .all || filter == .songs) && !results.songs.isEmpty {
            if filter == .all { SectionTitle(title: "Songs") }
            SongList(songs: results.songs, dividerInset: 0)
        }
    }
}
