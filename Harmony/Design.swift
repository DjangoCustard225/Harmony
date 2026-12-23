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
    /// The faint outline that keeps small covers distinct; large covers draw their own edge.
    var bordered = true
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
                if bordered {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(
                        theme.border, lineWidth: 1)
                }
            }
            .task(id: "\(store.sessionID.uuidString):\(id ?? ""):\(size)") {
                guard let id, let library = store.library else {
                    image = nil
                    return
                }
                // The previous cover stays until the new one is ready, so nothing flashes in between.
                let result = await store.artwork.image(id: id, library: library, size: size)
                if !Task.isCancelled { image = result }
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
            context.stroke(circle(side * 0.72), with: .color(.primary.opacity(0.06)), lineWidth: side * 0.10)
            context.stroke(circle(side * 0.54), with: .color(.primary.opacity(0.10)), lineWidth: 1)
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
                NavigationLink(value: LibraryPage.album(album)) {
                    AlbumCard(album: album)
                }
                .buttonStyle(.plain).hoverEffect(.lift)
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
        .disabled(!songs.contains { store.isDownloaded($0.id) })
        AddToPlaylistMenu(songs: songs)
    }
}

/// The controls under an album, playlist or artist heading, laid out like Apple Music's: a round
/// shuffle button, a wide white Play button and a round `trailing` button, all Liquid Glass.
struct PlaybackButtons<Trailing: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    let songs: [Song]
    var alignment = HorizontalAlignment.center
    /// The round button on the right, such as a `FavoriteButton`.
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let playable = songs.contains { store.isDownloaded($0.id) }
        GlassEffectContainer {
            HStack(spacing: 14) {
                Group {
                    Button {
                        store.player.shuffle(songs)
                    } label: {
                        GlassCircle(symbol: "shuffle")
                    }
                    .accessibilityLabel("Shuffle")
                    Button {
                        store.player.play(songs)
                    } label: {
                        // White on dark pages, black on light ones.
                        let light = colorScheme == .light
                        Label("Play", systemImage: "play.fill")
                            .font(.headline).foregroundStyle((light ? Color.white : .black).opacity(playable ? 1 : 0.6))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .frame(width: 160, height: GlassCircle.side)
                            .contentShape(.capsule)
                            .glassEffect(
                                .regular.tint((light ? Color.black : .white).opacity(playable ? 1 : 0.35))
                                    .interactive(playable), in: .capsule)
                    }
                }
                // Nothing to play yet; the trailing button stays available, for example on an empty playlist.
                .disabled(!playable)
                trailing
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    }
}

/// A round Liquid Glass button face with a symbol, used beside the Play button. Glass ignores
/// `opacity`, so a disabled button dims its symbol.
struct GlassCircle: View {
    static let side: CGFloat = 52
    @Environment(\.isEnabled) private var isEnabled
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.35))
            .frame(width: Self.side, height: Self.side)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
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
    /// Album and playlist pages are filled with their cover's colour, so they stay dark in light
    /// mode; the artist page fades into the page background and follows the appearance setting.
    func artworkPage(alwaysDark: Bool = true) -> some View {
        ignoresSafeArea(.container, edges: .top)
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .modifier(ArtworkScrollEdges())
            .tint(.primary)
            .toolbarBackground(.hidden, for: .navigationBar)
            .modifier(DarkScheme(enabled: alwaysDark))
    }
}

/// Keeps pages filled with a cover's colour dark in light mode, with the tab bar left light.
private struct DarkScheme: ViewModifier {
    @Environment(AppNavigation.self) private var navigation
    let enabled: Bool
    /// The app's appearance, read from above this page's own dark override.
    @Environment(\.colorScheme) private var appearance

    func body(content: Content) -> some View {
        if enabled && !navigation.hasSidebar {
            content.toolbarColorScheme(.dark, for: .navigationBar).environment(\.colorScheme, .dark)
                .toolbarColorScheme(appearance == .light ? .light : nil, for: .tabBar)
        } else {
            content
        }
    }
}

/// Marks the song that's playing with the Dynamic Island's visualizer: five thin bars, bass on the
/// left and treble on the right, that move with the music. They're tinted with the cover's colour
/// and fade to white at the top. Paused, they shrink into five dimmed dots, so the song is still
/// marked; with Reduce Motion they stay as dots.
struct PlayingIndicator: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var interface: PlaybackInterfaceState
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 17
    @State private var motion = BarMotion()
    /// True briefly after pausing, while the bars shrink into dots.
    @State private var settling = false

    var body: some View {
        let moving = interface.isPlaying && !reduceMotion
        let barWidth = max(1.5, height * 0.13)
        // Every display frame, so the bars glide between the meter's readings and into dots.
        TimelineView(.animation(paused: !moving && !settling)) { context in
            let heights = motion.step(
                toward: moving ? interface.levels.levels : [], at: context.date)
            HStack(spacing: height * 0.15) {
                ForEach(0..<AudioLevelMeter.bands, id: \.self) { band in
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.primary.opacity(0.9), theme.playerPrimary.mix(with: .white, by: 0.15)],
                                startPoint: .top, endPoint: .bottom)
                        )
                        // At rest a bar is as tall as it is wide: a dot.
                        .frame(width: barWidth, height: barWidth + (height - barWidth) * heights[band])
                }
            }
            .frame(height: height)
        }
        .opacity(interface.isPlaying ? 1 : 0.5)
        .animation(.easeOut(duration: 0.25), value: interface.isPlaying)
        .task(id: moving) {
            // Keep drawing for a moment after a pause, so the bars shrink into dots.
            guard !moving else { return }
            settling = true
            try? await Task.sleep(for: .milliseconds(600))
            settling = false
        }
        .accessibilityElement()
        .accessibilityLabel(interface.isPlaying ? "Now playing" : "Paused")
    }
}

/// The bars' shown heights, eased toward the meter's levels each frame: quick to rise with a beat,
/// slower to fall. Not observed, since the timeline redraws every frame anyway.
private final class BarMotion {
    private var heights = [CGFloat](repeating: 0, count: AudioLevelMeter.bands)
    private var last: Date?

    func step(toward targets: [Float], at date: Date) -> [CGFloat] {
        let elapsed = min(0.1, max(0, date.timeIntervalSince(last ?? date)))
        last = date
        for band in heights.indices {
            let target = band < targets.count ? CGFloat(targets[band]) : 0
            let rate: Double = target > heights[band] ? 28 : 8
            heights[band] += (target - heights[band]) * CGFloat(1 - exp(-rate * elapsed))
        }
        return heights
    }
}

struct SongRow: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
    let song: Song
    /// An extra "Remove from …" item for the row's menu.
    var removal: SongRemoval? = nil
    var action: () -> Void
    var body: some View {
        let downloading = !store.isDownloaded(song.id)
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 10) {
                    ArtworkView(id: song.coverArt, size: 192).frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.subheadline.weight(.medium)).foregroundStyle(
                            interface.current?.id == song.id ? theme.accent : .primary
                        ).lineLimit(2)
                        Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if interface.current?.id == song.id {
                        // The accent is white like every title, so mark the playing song with a symbol.
                        PlayingIndicator()
                    }
                }.frame(minHeight: 44).contentShape(Rectangle()).padding(.vertical, 4)
                    .opacity(downloading ? 0.4 : 1)
            }.buttonStyle(.plain).disabled(downloading)
                .accessibilityValue(downloading ? "Not downloaded" : "")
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
    let song: Song
    var removal: SongRemoval? = nil
    /// Off on the song's own album page.
    var showsAlbum = true
    /// Whether the menu is in the player, which closes to show a page.
    var inPlayer = false
    var body: some View {
        Menu {
            SongMenuItems(song: song, removal: removal, showsAlbum: showsAlbum, inPlayer: inPlayer)
        } label: {
            Image(systemName: "ellipsis").font(.body).foregroundStyle(theme.secondary).frame(width: 36, height: 44)
                .contentShape(Rectangle())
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
        let album = showsAlbum ? store.album(song.albumId) : nil
        let artist = store.artistPage(for: song)
        if album != nil || artist != nil {
            Menu {
                if let album {
                    Button("Album", systemImage: "square.stack") { store.pageRequest = .album(album) }
                }
                if let artist {
                    Button("Artist", systemImage: "music.microphone") { store.pageRequest = .artist(artist) }
                }
            } label: {
                Label("Go to", systemImage: "arrow.forward.circle")
            }
        }
        if let removal {
            Button(removal.title, systemImage: "minus.circle", role: .destructive, action: removal.action)
        }
        SongFileActions(song: song, inPlayer: inPlayer)
    }
}

/// "Add to Playlist" submenu: existing playlists, newest first, plus a new one.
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
    @Environment(AppStore.self) private var store
    let songs: [Song]
    var body: some View {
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
    }
}

/// Centered empty page with a direct way to import music.
struct LibraryEmptyState: View {
    @Environment(AppStore.self) private var store
    let title: String
    let symbol: String
    var body: some View {
        if !store.isLibraryLoaded {
            LibraryLoadingIndicator()
        } else if store.library == nil {
            ContentUnavailableView(
                "Library unavailable", systemImage: "exclamationmark.triangle",
                description: Text("Harmony couldn’t open your music. Restart the app to try again."))
        } else {
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } actions: {
                ImportMusicButton().padding(.top, 8)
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
