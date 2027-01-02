import SwiftUI
import HarmonyCore

struct MusicSearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @Binding var query: String
    @State private var results = SearchResults()
    @State private var filter = SearchFilter.all
    /// What `results` was searched for; they stay up while typing pauses before the next search.
    @State private var searched = ""
    /// Nothing as soon as the search closes, rather than once the field has emptied.
    private var term: String {
        navigation.searching ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }
    private enum SearchFilter: String, CaseIterable {
        case all = "All", albums = "Albums", artists = "Artists", songs = "Songs"
    }

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if store.songs.isEmpty {
                LibraryEmptyState(title: "Nothing to Search", symbol: "magnifyingglass")
            } else if term.isEmpty, !store.genres.isEmpty {
                ScrollView { GenreTiles(genres: store.genres).scrollPageContent() }.steadyBottom()
            } else if term.isEmpty {
                ContentUnavailableView(
                    "Search Your Library", systemImage: "magnifyingglass",
                    description: Text("Find albums, artists, and songs."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !visibleResultsEmpty {
                            resultContent
                        } else if searched != term {
                            LibraryLoadingIndicator().accessibilityLabel("Searching").frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        } else {
                            ContentUnavailableView.search(text: term).padding(.top, 24)
                        }
                    }.scrollPageContent(vertical: 16)
                }
                // New results start at the top. A shorter list would be blank where a longer one was scrolled to.
                .steadyBottom().id("\(filter.rawValue):\(searched)")
            }
        }
        .navigationTitle("Search").navigationBarTitleDisplayMode(.large).pageBackground()
        .searchable(
            text: $query, isPresented: $navigation.searching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Artists, Albums, Songs"
        )
        .searchScopes($filter, activation: .onTextEntry) {
            ForEach(SearchFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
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
        .task(id: "\(store.catalogRevision):\(term)") {
            guard !term.isEmpty else {
                results = SearchResults()
                searched = ""
                // The next search starts with everything. The filters are still on screen while this one closes.
                if !navigation.searching, (try? await Task.sleep(for: .seconds(1))) != nil { filter = .all }
                return
            }
            // Wait for a pause in typing; a newer query cancels this one and owns the state.
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            let found = await store.search(term)
            guard !Task.isCancelled else { return }
            results = found
            searched = term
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
