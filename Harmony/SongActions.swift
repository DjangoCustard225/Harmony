import HarmonyCore
import SwiftUI

/// Menu items that play or queue a group of songs: an album, playlist or artist.
struct SongCollectionActions: View {
    @Environment(AppStore.self) private var store
    let songs: [Song]
    private var player: PlayerStore { store.player }
    var body: some View {
        Section {
            Button("Play", systemImage: "play.fill") { player.play(songs) }
            Button("Shuffle", systemImage: "shuffle") { player.shuffle(songs) }
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) }
            Button("Add to Queue", systemImage: "text.badge.plus") { player.addToQueue(songs) }
        }
        .disabled(!songs.contains { store.isDownloaded($0.id) })
        AddToPlaylistMenu(songs: songs)
    }
}

/// A "Remove from …" action offered in a song's menu, such as removing it from a playlist.
struct SongRemoval {
    let title: String
    let action: () -> Void
}

/// The "…" button at the end of a song row.
struct SongMenu: View {
    @Environment(\.appTheme) private var theme
    let song: Song
    var removal: SongRemoval? = nil
    /// Off on the song's own album page.
    var showsAlbum = true
    /// Whether it's beside the playing song rather than on a page.
    var inPlayer = false
    var body: some View {
        Menu {
            SongMenuItems(song: song, removal: removal, showsAlbum: showsAlbum, inPlayer: inPlayer)
        } label: {
            Image(systemName: "ellipsis").font(.body).foregroundStyle(theme.secondary)
                .frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(song.title)")
    }
}

/// What a song's menu offers, behind its "…" button or a long press.
struct SongMenuItems: View {
    @Environment(AppStore.self) private var store
    let song: Song
    var removal: SongRemoval? = nil
    var showsAlbum = true
    /// Whether the menu is in the player, which closes to show a page.
    var inPlayer = false
    var body: some View {
        Group {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                store.player.playNext([song])
            }
            Button("Add to Queue", systemImage: "text.badge.plus") { store.player.addToQueue([song]) }
        }
        .disabled(!store.isDownloaded(song.id))
        AddToPlaylistMenu(songs: [song])
        FavoriteButton(id: song.id, kind: .song)
        Section {
            if showsAlbum, let album = store.album(song.albumId) {
                Button("Go to Album", systemImage: "square.stack") { store.pageRequest = .album(album) }
            }
            if let artist = store.artistPage(for: song) {
                Button("Go to Artist", systemImage: "music.microphone") { store.pageRequest = .artist(artist) }
            }
        }
        if let removal {
            Button(removal.title, systemImage: "minus.circle", role: .destructive, action: removal.action)
        }
        SongFileActions(song: song, inPlayer: inPlayer)
    }
}

/// Adds or removes a song, album, artist or playlist from Favorites, from a menu.
struct FavoriteButton: View {
    @Environment(AppStore.self) private var store
    let id: String
    let kind: Favorites.Kind
    var body: some View {
        let favorite = store.isFavorite(id, as: kind)
        Button(
            favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "star.slash" : "star"
        ) { store.toggleFavorite(id, as: kind) }
    }
}

/// The round favourite button beside an album's or playlist's Play button.
struct FavoriteCircle: View {
    let id: String
    let kind: Favorites.Kind
    var body: some View { FavoriteToggle(id: id, kind: kind) { GlassCircle(symbol: $0) } }
}

/// A star that's filled while something is a favourite. `label` draws the symbol it's given.
struct FavoriteToggle<Label: View>: View {
    @Environment(AppStore.self) private var store
    let id: String
    let kind: Favorites.Kind
    @ViewBuilder let label: (String) -> Label
    var body: some View {
        let favorite = store.isFavorite(id, as: kind)
        Button {
            store.toggleFavorite(id, as: kind)
        } label: {
            label(favorite ? "star.fill" : "star")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: favorite)
        .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
    }
}

/// "Add to Playlist" submenu: existing playlists, newest first, plus a new one.
///
/// A page's toolbar builds its whole menu as the page opens, so the rows share one symbol: looking it
/// up for every playlist held up the page.
struct AddToPlaylistMenu: View {
    let songs: [Song]
    var body: some View {
        Menu {
            AddToPlaylistItems(songs: songs)
        } label: {
            Label("Add to Playlist", systemImage: "music.note.list")
        }
        .disabled(songs.isEmpty)
    }
}

/// The choices inside an "Add to Playlist" menu.
struct AddToPlaylistItems: View {
    private static let symbol = UIImage(systemName: "music.note.list") ?? UIImage()
    @Environment(AppStore.self) private var store
    let songs: [Song]
    var body: some View {
        Button("New Playlist…", systemImage: "plus") { store.newPlaylistRequest = songs }
        if !store.playlists.isEmpty, !songs.isEmpty {
            Section {
                ForEach(store.playlists.reversed()) { playlist in
                    Button {
                        store.addToPlaylist(songs, playlist)
                    } label: {
                        Label {
                            Text(playlist.name)
                        } icon: {
                            Image(uiImage: Self.symbol)
                        }
                    }
                }
            }
        }
    }
}
