import SwiftUI
import HarmonyCore

/// The playing song above the tab bar, with play/pause and next.
struct MiniPlayer: View {
    static let artworkPixels = 128
    static let artworkSide: CGFloat = 40
    static let artworkRadius: CGFloat = 8
    /// Where the title starts and how much room the buttons take at the other end.
    static let titleInset: CGFloat = 64
    static let buttonsWidth: CGFloat = 100
    static let spacing: CGFloat = 4
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface
    private var player: PlayerStore { store.player }

    var body: some View {
        if let song = interface.current {
            HStack(spacing: Self.spacing) {
                Button {
                    player.expanded = true
                } label: {
                    HStack(spacing: 10) {
                        ArtworkView(
                            id: song.coverArt, size: Self.artworkPixels, cornerRadius: Self.artworkRadius
                        )
                        .frame(width: Self.artworkSide, height: Self.artworkSide)
                        .background { MiniPlayerProbe(anchor: store.miniPlayer) }
                        MiniPlayerTitle(song: song)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(MiniPlayerButtonStyle(anchor: store.miniPlayer)).accessibilityLabel(
                    "Now playing: \(song.title) by \(song.artistName). Open player"
                )
                Button {
                    player.toggle()
                } label: {
                    MiniPlayerSymbol.playPause
                }.buttonStyle(.plain).foregroundStyle(.primary).accessibilityLabel(
                    interface.isPlaying || interface.buffering ? "Pause" : "Play")
                Button {
                    player.next()
                } label: {
                    MiniPlayerSymbol.next
                }
                .buttonStyle(.plain).foregroundStyle(.primary).accessibilityLabel("Next song")
            }.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 4)
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
                // The accessory lives in the tab bar, outside the hidden main content, so it's hidden
                // here too while the full-screen player covers it.
                .accessibilityHidden(interface.expanded)
        }
    }
}

/// The glass lights up under the finger, so the title itself doesn't change.
private struct MiniPlayerButtonStyle: ButtonStyle {
    let anchor: MiniPlayerAnchor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, pressed in anchor.onPress?(pressed) }
    }
}

struct MiniPlayerTitle: View {
    @Environment(\.appTheme) private var theme
    @Environment(PlaybackInterfaceState.self) private var interface
    let song: Song

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(interface.error == nil ? song.artistName : "Playback needs attention")
                .font(.caption2).foregroundStyle(theme.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum MiniPlayerSymbol: View {
    case playPause, next

    var body: some View {
        switch self {
        case .playPause: PlayPause()
        case .next: Image(systemName: "forward.fill").font(.title3).frame(width: 44, height: 44)
        }
    }

    private struct PlayPause: View {
        @Environment(\.appTheme) private var theme
        @Environment(PlaybackInterfaceState.self) private var interface
        var body: some View {
            Group {
                if interface.buffering {
                    ProgressView().tint(theme.accent)
                } else {
                    Image(systemName: interface.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                }
            }.frame(width: 44, height: 44)
        }
    }
}

/// The mini player on iPad: a floating bar with every control, like Apple Music's.
struct FloatingPlayer: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface
    private var player: PlayerStore { store.player }

    var body: some View {
        if let song = interface.current {
            let playing = interface.isPlaying || interface.buffering
            HStack(spacing: 2) {
                button("shuffle", label: "Shuffle", small: true, on: interface.queue.shuffled) {
                    player.toggleShuffle()
                }
                button("backward.fill", label: "Previous song") { player.previous() }
                button(playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play") { player.toggle() }
                button("forward.fill", label: "Next song") { player.next() }
                button(
                    interface.queue.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat", small: true,
                    on: interface.queue.repeatMode != .off
                ) { player.cycleRepeat() }
                Button {
                    player.expanded = true
                } label: {
                    HStack(spacing: 10) {
                        ArtworkView(id: song.coverArt, size: 128, cornerRadius: 6).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(song.title).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                            Text(interface.error == nil ? song.artistName : "Playback needs attention")
                                .font(.footnote).foregroundStyle(theme.secondary)
                        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.accessibilityLabel("Now playing: \(song.title) by \(song.artistName). Open player")
                    .padding(.horizontal, 8)
                SongMenu(song: song, inPlayer: true)
                button("quote.bubble", label: "Lyrics", small: true, on: true) { open(.lyrics) }
                button("list.bullet", label: "Queue", small: true, on: true) { open(.queue) }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .glassEffect(.regular.interactive(), in: .capsule)
            .frame(maxWidth: 640).padding(.horizontal, 20).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .transaction { $0.animation = nil }
        }
    }

    private func open(_ panel: PlayerPanel) {
        store.playerPanelRequest = panel
        player.expanded = true
    }

    private func button(
        _ symbol: String, label: String, small: Bool = false, on: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(small ? .subheadline.weight(.medium) : .title3)
                .foregroundStyle(small && !on ? AnyShapeStyle(theme.secondary) : AnyShapeStyle(.primary))
                .frame(width: small ? 36 : 42, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(label).hoverEffect()
    }
}

extension View {
    /// Floats the player over a tab's pages beside the sidebar, where iOS would stretch its own bar across.
    func floatingPlayer() -> some View { modifier(FloatingPlayerInset()) }
}

private struct FloatingPlayerInset: ViewModifier {
    @Environment(AppNavigation.self) private var navigation
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if navigation.hasSidebar { FloatingPlayer() }
        }
        // Only searching types into a page. Elsewhere a keyboard, such as a playlist's name prompt's, would
        // leave the player floating mid-screen.
        .ignoresSafeArea(navigation.hasSidebar && navigation.tab != .search ? .keyboard : [], edges: .bottom)
    }
}
