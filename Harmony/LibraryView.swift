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
    @Environment(AppNavigation.self) private var navigation
    @ScaledMetric(relativeTo: .title3) private var iconWidth: CGFloat = 32

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // The sidebar lists these itself.
                if !navigation.hasSidebar {
                    ForEach(LibrarySection.allCases) { section in
                        link(section)
                        RowDivider(inset: section == LibrarySection.allCases.last ? 0 : iconWidth + 16)
                    }
                }
                if !store.isLibraryLoaded {
                    LibraryLoadingIndicator().frame(maxWidth: .infinity).padding(.top, 40)
                } else if store.recentAlbums.isEmpty {
                    LibraryEmptyState(title: "No Music", symbol: "music.note")
                } else {
                    if !navigation.hasSidebar {
                        // Larger than elsewhere, below links as large as other headings.
                        Text("Recently Added").font(.title2.weight(.bold)).foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 28).padding(.bottom, 14)
                    }
                    AlbumGrid(albums: store.recentAlbums)
                }
            }
            .scrollPageContent()
        }
        .steadyBottom()
        .navigationTitle(navigation.hasSidebar ? "Recently Added" : "Library")
        .pageBackground()
    }

    private func link(_ section: LibrarySection) -> some View {
        NavigationLink(value: LibraryPage.section(section)) {
            HStack(spacing: 16) {
                Image(systemName: section.symbol).font(.title3).foregroundStyle(theme.secondary).frame(width: iconWidth)
                Text(section.title).font(.title3).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondary)
            }
            .padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Shown at launch while a large library is read. Most are ready sooner, so it waits rather than flash.
struct LibraryLoadingIndicator: View {
    @State private var visible = false

    var body: some View {
        ProgressView().opacity(visible ? 1 : 0).task {
            try? await Task.sleep(for: .milliseconds(400))
            visible = true
        }
    }
}

/// The full list of albums, artists or songs, opened from the Library tab.
struct LibraryView: View {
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
    /// What the list is sorted by, if it's in alphabetical order.
    private var names: @Sendable () -> [IndexedName] {
        switch category {
        case .albums:
            let albums = store.albumOrder == .newest ? [] : albums
            return { albums.map { IndexedName(name: $0.name, id: $0.id) } }
        case .artists:
            let artists = store.artists
            return { artists.map { IndexedName(name: $0.name, id: $0.id) } }
        case .songs:
            let songs = songs
            switch store.songOrder {
            case .title: return { songs.map { IndexedName(name: $0.title, id: $0.id) } }
            case .artist: return { songs.map { IndexedName(name: $0.artistName, id: $0.id) } }
            case .album: return { songs.map { IndexedName(name: $0.album ?? "", id: $0.id) } }
            case .recentlyAdded, .duration: return { [] }
            }
        }
    }
    var body: some View {
        @Bindable var store = store
        Group {
            if isEmpty {
                emptyState
            } else {
                ScrollView { content.scrollPageContent() }.steadyBottom()
                    .letterIndex(
                        id: "\(store.catalogRevision):\(store.albumOrder):\(store.songOrder)", names: names)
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
                        Section("Sort By") {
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
            ArtistList(artists: store.artists)
        case .songs:
            VStack(alignment: .leading, spacing: 0) {
                SongList(songs: songs)
                TrackListFooter(songs: songs)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch category {
        case .albums:
            LibraryEmptyState(
                title: "No Albums", symbol: "square.stack")
        case .artists:
            LibraryEmptyState(
                title: "No Artists", symbol: "person.2")
        case .songs:
            LibraryEmptyState(
                title: "No Songs", symbol: "music.note")
        }
    }
}
