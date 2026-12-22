import SwiftUI
import HarmonyCore

extension EnvironmentValues {
    /// Pushes an album onto the surrounding `AlbumNavigationStack`, for menu items such as "Go to Album".
    @Entry var openAlbum: ((Album) -> Void)? = nil
}

/// A tab's navigation stack, with stable routes for opening albums from menus and pages the
/// player asks for (see `AppStore.pageRequest`).
struct AlbumNavigationStack<Root: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var interface: PlaybackInterfaceState
    let tab: AppTab
    @ViewBuilder var root: Root

    /// Whether this stack's tab is showing with the player closed, so a requested page slides in
    /// where it can be seen.
    private var isActive: Bool { navigation.tab == tab && !interface.expanded }

    var body: some View {
        NavigationStack(path: navigation.path(tab)) {
            root.navigationDestination(for: LibraryPage.self) { page in
                switch page {
                case .section(let section): LibrarySectionView(section: section)
                case .album(let album): AlbumDetailView(album: album)
                case .artist(let artist): ArtistDetailView(artist: artist)
                case .playlist(let playlist): PlaylistDetailView(playlistID: playlist.id)
                case .folder(let folder, let path): FolderBrowserView(folder: folder, path: path)
                case .songInfo(let song): TrackInfoView(song: song)
                }
            }
        }
        .id(navigation.revisions[tab])
        .tint(theme.accent)
        .floatingPlayer()
        .reportsTabBarPlacement(for: tab)
        .environment(\.openAlbum) { navigation.paths[tab, default: []].append(.album($0)) }
        .onChange(of: store.pageRequest, initial: true) { openRequestedPage() }
        .onChange(of: isActive) { openRequestedPage() }
    }

    private func openRequestedPage() {
        guard isActive, let page = store.pageRequest else { return }
        store.pageRequest = nil
        navigation.paths[tab, default: []].append(page)
    }
}

struct LibrarySectionView: View {
    let section: LibrarySection
    var body: some View {
        switch section {
        case .albums: LibraryView(category: .albums)
        case .artists: LibraryView(category: .artists)
        case .songs: LibraryView(category: .songs)
        case .playlists: PlaylistsView()
        case .favorites: FavoritesView()
        }
    }
}

/// The long-press preview: a large cover with its details on a raised card, like the TV app.
struct AlbumPreview: View {
    @Environment(\.appTheme) private var theme
    let album: Album
    private var details: String {
        [album.year.map(String.init), album.genre].compactMap { $0 }.joined(separator: " · ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ArtworkView(id: album.coverArt, size: 600, cornerRadius: 10)
                .frame(width: 268, height: 268).padding(.bottom, 10)
            Text(album.name).font(.title3).foregroundStyle(.white).lineLimit(2)
            Text(album.artistName).font(.body).foregroundStyle(theme.secondary).lineLimit(1)
            if !details.isEmpty {
                Text(details).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
        .background(Color(white: 0.12))
        .environment(\.colorScheme, .dark)
    }
}
