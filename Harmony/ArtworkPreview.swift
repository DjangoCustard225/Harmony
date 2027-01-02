import HarmonyCore
import SwiftUI

extension View {
    /// Shows `items` with a large picture on a raised card when this is held. A `List` lifts its whole row for that.
    func artworkMenu(
        inList: Bool = false, @ViewBuilder _ items: () -> some View, @ViewBuilder preview: @escaping () -> some View
    ) -> some View {
        modifier(ArtworkMenu(inList: inList, items: items(), preview: preview))
    }
}

private enum PreviewCard {
    static let picture: CGFloat = 268
    static let margin: CGFloat = 16
    static let radius: CGFloat = 10
    /// White in light mode, like the menu below it.
    static let background = Color(
        uiColor: UIColor { $0.userInterfaceStyle == .light ? .white : UIColor(white: 0.12, alpha: 1) })
}

private struct ArtworkMenu<Items: View, Preview: View>: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    let inList: Bool
    let items: Items
    let preview: () -> Preview

    func body(content: Content) -> some View {
        // The card takes the outline's corners. It has to be a plain rounded rectangle as large as the view: with
        // any other, the system cuts the card down to size at once when it closes, instead of shrinking it.
        let corners = PreviewCard.radius + PreviewCard.margin
        // Keeps those corners from cutting into what's held.
        let room: CGFloat = inList ? 0 : 8
        content.padding(room)
            .contentShape(
                inList ? [] : .contextMenuPreview, .rect(cornerRadius: corners, style: .continuous)
            )
            .contentShape(inList ? [] : .interaction, Rectangle().inset(by: room))
            .contextMenu {
                items
            } preview: {
                // Previews are drawn outside this view, so hand them what the artwork needs.
                preview().environment(store).environment(\.appTheme, theme)
            }
            .padding(-room)
    }
}

/// The long-press preview: a large picture with its details on a raised card, like the TV app.
private struct ArtworkPreview<Picture: View>: View {
    let title: String
    var subtitle: String?
    var details: [String?] = []
    @ViewBuilder let picture: Picture

    var body: some View {
        let details = details.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 4) {
            picture.frame(width: PreviewCard.picture, height: PreviewCard.picture)
                .clipShape(.rect(cornerRadius: PreviewCard.radius, style: .continuous)).padding(.bottom, 10)
            Text(title).font(.title3).foregroundStyle(.primary).lineLimit(2)
            Group {
                if let subtitle { Text(subtitle).font(.body) }
                if !details.isEmpty { Text(details).font(.subheadline) }
            }.foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(PreviewCard.margin)
        .frame(width: PreviewCard.picture + PreviewCard.margin * 2, alignment: .leading)
        .background(PreviewCard.background)
    }
}

// Each finds what it shows by itself, so that's only done once it opens, not for every row.

struct AlbumPreview: View {
    let album: Album
    var body: some View {
        ArtworkPreview(
            title: album.name, subtitle: album.artistName, details: [album.year.map(String.init), album.genre]
        ) { ArtworkView(id: album.coverArt, size: 600, cornerRadius: PreviewCard.radius) }
    }
}

struct SongPreview: View {
    @Environment(AppStore.self) private var store
    let song: Song
    var body: some View {
        ArtworkPreview(
            title: song.title, subtitle: song.artistName,
            details: [song.album, store.album(song.albumId)?.year.map(String.init)]
        ) { ArtworkView(id: song.coverArt, size: 600, cornerRadius: PreviewCard.radius) }
    }
}

struct ArtistPreview: View {
    @Environment(AppStore.self) private var store
    let artist: Artist
    var body: some View {
        let albums = store.albums.count { $0.artistId == artist.id }
        ArtworkPreview(
            title: artist.name, details: [counted(albums, "album"), counted(store.songs(by: artist).count, "song")]
        ) { ArtistPortraitView(artist: artist, size: 600) }
    }
}

struct PlaylistPreview: View {
    @Environment(AppStore.self) private var store
    let playlist: Playlist
    var body: some View {
        let songs = store.songs(in: playlist)
        ArtworkPreview(title: playlist.name, details: [SongSummary.text(songs)]) {
            ArtworkMosaic(ids: store.playlistCovers(songs))
        }
    }
}

struct GenrePreview: View {
    @Environment(AppStore.self) private var store
    let genre: Genre
    var body: some View {
        let albums = genre.albumIDs.lazy.compactMap { store.album($0) }
        ArtworkPreview(title: genre.name, details: [counted(genre.albumIDs.count, "album")]) {
            ArtworkMosaic(ids: Array(albums.compactMap(\.coverArt).prefix(4)))
        }
    }
}

struct FolderPreview: View {
    @Environment(AppStore.self) private var store
    let name: String
    let songIDs: () -> [String]
    var body: some View {
        let songs = store.songs(withIDs: songIDs())
        ArtworkPreview(title: name, details: [SongSummary.text(songs)]) {
            ArtworkMosaic(ids: store.playlistCovers(songs))
        }
    }
}
