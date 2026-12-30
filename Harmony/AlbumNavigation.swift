import SwiftUI
import HarmonyCore

extension EnvironmentValues {
    @Entry var openAlbum: OpenAlbum? = nil
}

/// Pushes an album onto the surrounding `AlbumNavigationStack`, for menu items such as "Go to Album".
/// Comparable, unlike a closure, so album cards aren't redrawn whenever a page opens or closes.
struct OpenAlbum: Equatable {
    let navigation: AppNavigation
    let tab: AppTab

    @MainActor func callAsFunction(_ album: Album) {
        navigation.paths[tab, default: []].append(.album(album))
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.navigation === rhs.navigation && lhs.tab == rhs.tab }
}

/// A tab's navigation stack, with stable routes for opening albums from menus and pages the
/// player asks for (see `AppStore.pageRequest`).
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
        .environment(\.openAlbum, OpenAlbum(navigation: navigation, tab: tab))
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

/// Opens the pages the player asks for. Apart from the stack, so its pages aren't updated as the player moves.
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
