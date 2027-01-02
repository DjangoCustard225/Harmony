import SwiftUI
import HarmonyCore

/// A tab's navigation stack, which also opens the pages that menus and the player ask for (see
/// `AppStore.pageRequest`).
struct AlbumNavigationStack<Root: View>: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.appTheme) private var theme
    let tab: AppTab
    @ViewBuilder var root: Root

    var body: some View {
        NavigationStack(path: navigation.path(tab)) {
            root.navigationDestination(for: LibraryPage.self) { LibraryPageView(page: $0) }
        }
        .id(navigation.revisions[tab])
        .tint(theme.accent)
        .measuresBottomBars()
        .floatingPlayer()
        .reportsTabBarPlacement(for: tab)
        .modifier(PageRequests(tab: tab))
    }
}

/// A page as the library has it now, which can have changed since the page was opened.
private struct LibraryPageView: View {
    @Environment(AppStore.self) private var store
    let page: LibraryPage

    var body: some View {
        switch page {
        case .section(let section): section.destination
        case .album(let album): AlbumDetailView(album: album)
        case .artist(let artist): ArtistDetailView(artist: store.artist(artist.id) ?? artist)
        case .playlist(let playlist): PlaylistDetailView(playlistID: playlist.id)
        case .folder(let folder, let path): FolderBrowserView(folder: folder, path: path)
        case .songInfo(let song): TrackInfoView(song: song)
        case .genre(let genre): GenreAlbumsView(genre: genre)
        case .songs(let songs, let title):
            ShelfPage(title: title) { SongList(songs: songs.compactMap { store.song($0.id) }) }
        case .albums(let albums, let title):
            ShelfPage(title: title) { AlbumGrid(albums: albums.compactMap { store.album($0.id) }) }
        case .artists(let artists, let title):
            ShelfPage(title: title) { ArtistList(artists: artists.compactMap { store.artist($0.id) }) }
        }
    }
}

/// Opens the pages that menus and the player ask for. Apart from the stack, so its pages aren't updated as the player moves.
private struct PageRequests: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @Environment(PlaybackInterfaceState.self) private var interface
    let tab: AppTab

    /// Whether this stack's tab is showing with the player closed, so a requested page slides in
    /// where it can be seen.
    private var isActive: Bool { navigation.tab == tab && !interface.expanded }

    func body(content: Content) -> some View {
        content
            .onChange(of: store.pageRequest, initial: true) { openRequestedPage() }
            .onChange(of: isActive) { openRequestedPage() }
    }

    private func openRequestedPage() {
        guard isActive, let page = store.pageRequest else { return }
        store.pageRequest = nil
        navigation.paths[tab, default: []].append(page)
    }
}
