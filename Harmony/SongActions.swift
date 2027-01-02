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
            QueueButtons(songs: songs)
        }
        .disabled(!songs.contains { store.isDownloaded($0.id) })
        AddToPlaylistMenu(songs: songs)
    }
}

extension View {
    /// The "…" menu at the top of a page that lists songs or albums, which plays or queues all of them.
    func collectionMenu(_ title: String, songs: [Song]) -> some View {
        toolbar {
            if !songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(title, systemImage: "ellipsis") { SongCollectionActions(songs: songs) }
                }
            }
        }
    }
}

/// Puts songs in the queue, and says so, since nothing else on the page shows it.
private struct QueueButtons: View {
    @Environment(AppStore.self) private var store
    let songs: [Song]
    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            confirm("Playing Next", "text.line.first.and.arrowtriangle.forward") { store.player.playNext(songs) }
        }
        Button("Add to Queue", systemImage: "text.badge.plus") {
            confirm("Added to Queue", "text.badge.checkmark") { store.player.addToQueue(songs) }
        }
    }

    private func confirm(_ text: String, _ symbol: String, _ action: () -> Void) {
        // With nothing playing they start right away, which needs no words.
        let waits = store.player.current != nil
        action()
        if waits { store.confirm(text, symbol: symbol) }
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
    var body: some View {
        Menu {
            SongMenuItems(song: song, removal: removal, showsAlbum: showsAlbum)
        } label: {
            Image(systemName: "ellipsis").font(.body).foregroundStyle(theme.secondary)
                .frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(song.title)")
    }
}

/// Opens what's held, since a tap on its preview only closes the menu.
struct GoToButton: View {
    @Environment(AppStore.self) private var store
    let title: String
    let page: LibraryPage
    var body: some View {
        Button(title, systemImage: "info.circle") { store.pageRequest = page }
    }
}

extension View {
    /// Opens a song's menu when its row is held, besides the "…" button.
    func songContextMenu(
        _ song: Song, removal: SongRemoval? = nil, showsAlbum: Bool = true
    ) -> some View {
        artworkMenu {
            SongMenuItems(song: song, removal: removal, showsAlbum: showsAlbum)
        } preview: {
            SongPreview(song: song)
        }
    }
}

/// What a song's menu offers, behind its "…" button or a long press.
struct SongMenuItems: View {
    @Environment(AppStore.self) private var store
    let song: Song
    var removal: SongRemoval? = nil
    var showsAlbum = true
    var body: some View {
        QueueButtons(songs: [song]).disabled(!store.isDownloaded(song.id))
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
        // The current tab opens it. The player has no pages of its own, so it closes.
        Button("Song Info", systemImage: "info.circle") { store.pageRequest = .songInfo(song) }
        Button("Remove Song", systemImage: "trash", role: .destructive) { store.songRemovalRequest = song }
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
        ) {
            store.toggleFavorite(id, as: kind)
            store.confirm(
                favorite ? "Removed from Favorites" : "Added to Favorites",
                symbol: favorite ? "star.slash" : "star.fill")
        }
    }
}

/// The round favourite button beside an album's or playlist's Play button.
struct FavoriteCircle: View {
    let id: String
    let kind: Favorites.Kind
    var body: some View { FavoriteToggle(id: id, kind: kind) { FlatCircle(symbol: $0) } }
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
        if songs.isEmpty {
            // A submenu that's disabled doesn't look it.
            Button("Add to Playlist", systemImage: "music.note.list") {}.disabled(true)
        } else {
            Menu("Add to Playlist", systemImage: "music.note.list") { AddToPlaylistItems(songs: songs) }
        }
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
                        store.confirm("Added to “\(playlist.name)”", symbol: "music.note.list")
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
