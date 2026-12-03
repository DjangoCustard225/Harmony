import SwiftUI
import HarmonyCore

struct MusicSearchView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    private var player: PlayerStore { store.player }
    @Binding var query: String
    @State private var results = SearchResults()
    @State private var filter = SearchFilter.all
    /// True while typing pauses before a search; earlier results stay up meanwhile.
    @State private var searching = false
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private enum SearchFilter: String, CaseIterable {
        case all = "All", albums = "Albums", artists = "Artists", songs = "Tracks"
    }

    var body: some View {
        Group {
            if store.songs.isEmpty {
                LibraryEmptyState(
                    title: "Nothing to search", symbol: "magnifyingglass",
                    message: "Import music to search your albums, artists and tracks.")
            } else if term.isEmpty {
                ContentUnavailableView(
                    "Search your library", systemImage: "magnifyingglass",
                    description: Text("Find albums, artists and tracks."))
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
                    }.padding(16)
                        .background { NativeScrollToTop().frame(width: 0, height: 0) }
                }
                .scrollIndicators(.never)
            }
        }
        .navigationTitle("Search").pageBackground()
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
            LazyVStack(spacing: 0) {
                ForEach(results.artists) { artist in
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
        }
        if (filter == .all || filter == .songs) && !results.songs.isEmpty {
            if filter == .all { SectionTitle(title: "Tracks") }
            LazyVStack(spacing: 0) {
                ForEach(Array(results.songs.enumerated()), id: \.element.id) { index, song in
                    VStack(spacing: 0) {
                        SongRow(song: song) { player.play(results.songs, at: index) }
                        Divider().overlay(theme.border).padding(.leading, 66)
                    }
                }
            }
        }
    }
}
