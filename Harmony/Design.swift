import SwiftUI
import HarmonyCore

enum Theme {
    static let background = Color(red: 0.035, green: 0.045, blue: 0.05)
    static let surface = Color(red: 0.075, green: 0.09, blue: 0.10)
    static let elevated = Color(red: 0.115, green: 0.13, blue: 0.14)
    static let defaultAccent = Color.white
    static let secondary = Color(red: 0.59, green: 0.65, blue: 0.63)
    static let border = Color.white.opacity(0.08)
    static let artworkCornerRadius: CGFloat = 3
    static let playerArtworkCornerRadius: CGFloat = 8
}

extension View {
    func pageBackground() -> some View {
        modifier(PageBackground())
    }
}

private struct PageBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.background(AppBackground()).scrollContentBackground(.hidden).scrollEdgeEffectStyle(.soft, for: .all)
            .toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)
            // Bars still shrink on scroll, but the page's insets stay put. Otherwise a swipe back that starts
            // with shrunk bars loops forever (iOS 27): new insets move the scroll offset, which resizes the bars.
            .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .navigationBar)
            .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .tabBar)
    }
}

struct ArtworkView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    let id: String?
    var size: Int = 600
    var cornerRadius: CGFloat = Theme.artworkCornerRadius
    @State private var image: UIImage?
    var body: some View {
        // A cached cover shows in the row's first frame, so scrolling back doesn't flash the placeholder.
        let shown = id.flatMap { store.artwork.cachedImage(id: $0, size: size) } ?? image
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let shown { Image(uiImage: shown).resizable().scaledToFill() } else { ArtworkPlaceholder() }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(
                    theme.border, lineWidth: 1)
            }
            .task(id: "\(store.sessionID.uuidString):\(id ?? ""):\(size)") {
                guard let id, let library = store.library else {
                    image = nil
                    return
                }
                image = store.artwork.cachedImage(id: id, size: size)
                if image != nil { return }
                let result = await store.artwork.image(id: id, library: library, size: size)
                guard !Task.isCancelled else { return }
                image = result
            }
            .accessibilityHidden(true)
    }
}

/// Drawn in one pass (no view tree per cover), since many show at once while covers load.
private struct ArtworkPlaceholder: View {
    @Environment(\.appTheme) private var theme
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func circle(_ diameter: CGFloat) -> Path {
                Path(
                    ellipseIn: CGRect(
                        x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter))
            }
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [theme.elevated, theme.surface]), startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)))
            context.stroke(circle(side * 0.72), with: .color(.white.opacity(0.06)), lineWidth: side * 0.10)
            context.stroke(circle(side * 0.54), with: .color(.white.opacity(0.10)), lineWidth: 1)
            context.fill(circle(side * 0.30), with: .color(.black.opacity(0.35)))
            let note = context.resolve(
                Text(Image(systemName: "music.note")).font(.system(size: max(1, side * 0.14), weight: .medium))
                    .foregroundStyle(.white.opacity(0.65)))
            context.draw(note, at: center, anchor: .center)
        }
    }
}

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
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.openAlbum) private var openAlbum
    let albums: [Album]
    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 12, alignment: .top)],
            alignment: .leading, spacing: 16
        ) {
            ForEach(albums) { album in
                NavigationLink {
                    AlbumDetailView(album: album)
                } label: {
                    AlbumCard(album: album)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    // Tapping a custom preview only closes the menu, so this opens the album instead.
                    if let openAlbum {
                        Button("Go to Album", systemImage: "info.circle") { openAlbum(album) }
                    }
                    SongCollectionActions(songs: store.album(album.id)?.songs ?? album.songs)
                } preview: {
                    // Previews are drawn outside this view, so hand them what the artwork needs.
                    AlbumPreview(album: album).environment(store).environment(\.appTheme, theme)
                }
            }
        }
    }
}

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
        .disabled(songs.isEmpty)
        AddToPlaylistMenu(songs: songs)
    }
}

/// The round play and shuffle buttons under an album, playlist or artist heading.
struct PlayShuffleButtons: View {
    @Environment(AppStore.self) private var store
    let songs: [Song]
    var body: some View {
        HStack(spacing: 20) {
            button("play.fill", label: "Play", nudge: 2) { store.player.play(songs) }
            button("shuffle", label: "Shuffle") { store.player.shuffle(songs) }
        }
        .frame(maxWidth: .infinity)
        .disabled(songs.isEmpty)
    }

    private func button(_ symbol: String, label: String, nudge: CGFloat = 0, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            // The play triangle sits optically centered with a small nudge.
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                .offset(x: nudge).frame(width: 44, height: 44)
        }
        .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle).foregroundStyle(.white)
        .accessibilityLabel(label)
    }
}

/// "12 songs · 48 min" under an album or playlist.
enum SongSummary {
    static func text(_ songs: [Song]) -> String {
        guard !songs.isEmpty else { return "Empty" }
        let duration = TimeLabel.duration(songs.reduce(0) { $0 + ($1.duration ?? 0) })
        return "\(counted(songs.count, "song")) · \(duration)"
    }
}

extension View {
    /// The shared look of album, playlist and artist pages: full-bleed artwork under a clear bar.
    func artworkPage() -> some View {
        ignoresSafeArea(.container, edges: .top)
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .modifier(ArtworkScrollEdges())
            .tint(.white)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// Marks the song that's playing. The bars animate while audio plays and rest while paused.
struct PlayingIndicator: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var interface: PlaybackInterfaceState
    var body: some View {
        Image(systemName: "waveform")
            .symbolEffect(
                .variableColor.iterative.dimInactiveLayers.nonReversing,
                isActive: interface.isPlaying && !reduceMotion
            )
            .foregroundStyle(theme.accent)
            .accessibilityLabel(interface.isPlaying ? "Now playing" : "Paused")
    }
}

struct SongRow: View {
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var interface: PlaybackInterfaceState
    let song: Song
    /// An extra "Remove from …" item for the row's menu.
    var removal: SongRemoval? = nil
    var action: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 10) {
                    ArtworkView(id: song.coverArt, size: 192).frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.subheadline.weight(.medium)).foregroundStyle(
                            interface.current?.id == song.id ? theme.accent : .white
                        ).lineLimit(2)
                        Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if interface.current?.id == song.id {
                        // The accent is white like every title, so mark the playing song with a symbol.
                        PlayingIndicator().font(.caption)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle()).padding(.vertical, 4)
            }.buttonStyle(.plain)
            SongMenu(song: song, removal: removal)
        }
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
    @Environment(AppStore.self) private var store
    let song: Song
    var removal: SongRemoval? = nil
    var body: some View {
        Menu {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                store.player.playNext([song])
            }
            Button("Add to Queue", systemImage: "text.badge.plus") { store.player.addToQueue([song]) }
            AddToPlaylistMenu(songs: [song])
            if let removal {
                Button(removal.title, systemImage: "minus.circle", role: .destructive, action: removal.action)
            }
            SongFileActions(song: song)
        } label: {
            Image(systemName: "ellipsis").font(.body).foregroundStyle(theme.secondary).frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(song.title)")
    }
}

/// "Add to Playlist" submenu: existing playlists, newest first, plus a new one.
struct AddToPlaylistMenu: View {
    @Environment(AppStore.self) private var store
    let songs: [Song]
    var body: some View {
        Menu {
            Button("New Playlist…", systemImage: "plus") { store.newPlaylistRequest = songs }
            if !store.playlists.isEmpty {
                Section {
                    ForEach(store.playlists.reversed()) { playlist in
                        Button(playlist.name, systemImage: "music.note.list") {
                            store.addToPlaylist(songs, playlist)
                        }
                    }
                }
            }
        } label: {
            Label("Add to Playlist", systemImage: "music.note.list")
        }
        .disabled(songs.isEmpty)
    }
}

/// Centered empty page with a direct way to import music.
struct LibraryEmptyState: View {
    @Environment(AppStore.self) private var store
    let title: String
    let symbol: String
    let message: String
    var body: some View {
        if store.library == nil {
            ContentUnavailableView(
                "Library unavailable", systemImage: "exclamationmark.triangle",
                description: Text("Harmony couldn’t open your music. Restart the app to try again."))
        } else {
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } description: {
                Text(message)
            } actions: {
                ImportMusicButton()
            }
        }
    }
}

struct ImportMusicButton: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        Button {
            store.importMode = .files
        } label: {
            if store.importing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Importing…")
                }
            } else {
                Label("Import music", systemImage: "plus")
            }
        }
        .buttonStyle(.glass).controlSize(.large)
        .disabled(store.libraryBusy)
    }
}

struct SectionTitle: View {
    let title: String
    var body: some View {
        Text(title).font(.title3.weight(.bold)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A load failure in the same centred style as the empty states, with a way to retry.
struct ErrorState: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Couldn’t load your music", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again", action: retry).buttonStyle(.glass)
        }
    }
}
