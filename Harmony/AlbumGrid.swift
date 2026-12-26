import HarmonyCore
import SwiftUI

struct AlbumCard: View {
    @Environment(\.appTheme) private var theme
    let album: Album
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ArtworkView(id: album.coverArt)
            Text(album.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(album.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .combine)
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 12, alignment: .top)],
            alignment: .leading, spacing: 16
        ) {
            ForEach(albums) { album in AlbumLink(album: album) { AlbumCard(album: album) } }
        }
    }
}

/// Opens an album when tapped, and its preview and actions when held.
struct AlbumLink<Label: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.openAlbum) private var openAlbum
    let album: Album
    @ViewBuilder var label: Label
    var body: some View {
        NavigationLink(value: LibraryPage.album(album)) { label }
            .buttonStyle(CardButtonStyle(dims: false)).hoverEffect(.lift)
            .contextMenu {
                // Tapping a custom preview only closes the menu, so this opens the album instead.
                if let openAlbum {
                    Button("Go to Album", systemImage: "info.circle") { openAlbum(album) }
                }
                AlbumMenuItems(album: album)
            } preview: {
                // Previews are drawn outside this view, so hand them what the artwork needs.
                AlbumPreview(album: album).environment(store).environment(\.appTheme, theme)
            }
    }
}

/// A view of its own, so the album's songs are only gathered once the menu opens, not for every cover.
private struct AlbumMenuItems: View {
    @Environment(AppStore.self) private var store
    let album: Album
    var body: some View {
        SongCollectionActions(songs: store.album(album.id)?.songs ?? album.songs)
        FavoriteButton(id: album.id, kind: .album)
    }
}
