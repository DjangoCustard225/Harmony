import SwiftUI
import HarmonyCore

extension EnvironmentValues {
    /// Pushes an album onto the surrounding `AlbumNavigationStack`, for menu items such as "Go to Album".
    @Entry var openAlbum: ((Album) -> Void)? = nil
}

/// An album or artist page asked for from outside a tab's navigation stack, such as the player.
enum LibraryPage: Hashable {
    case album(Album)
    case artist(Artist)
}

/// A tab's navigation stack, with stable routes for opening albums from menus and pages the
/// player asks for (see `AppStore.pageRequest`).
struct AlbumNavigationStack<Root: View>: View {
    @Environment(AppStore.self) private var store
    @State private var path = NavigationPath()
    /// Whether this stack's tab is showing with the player closed, so a requested page slides in
    /// where it can be seen.
    var isActive: Bool
    @ViewBuilder var root: Root

    var body: some View {
        NavigationStack(path: $path) {
            root.navigationDestination(for: Album.self) { AlbumDetailView(album: $0) }
                .navigationDestination(for: Artist.self) { ArtistDetailView(artist: $0) }
        }
        .environment(\.openAlbum) { path.append($0) }
        .onChange(of: store.pageRequest, initial: true) { openRequestedPage() }
        .onChange(of: isActive) { openRequestedPage() }
    }

    private func openRequestedPage() {
        guard isActive, let page = store.pageRequest else { return }
        store.pageRequest = nil
        switch page {
        case .album(let album): path.append(album)
        case .artist(let artist): path.append(artist)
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
