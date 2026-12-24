import HarmonyCore
import SwiftUI

/// The controls under an album, playlist or artist heading, laid out like Apple Music's: a round
/// shuffle button, a wide white Play button and a round `trailing` button, all Liquid Glass.
struct PlaybackButtons<Trailing: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    let songs: [Song]
    var alignment = HorizontalAlignment.center
    /// The round button on the right, such as a `FavoriteCircle`.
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
    var side = GlassCircle.side
    var faint = false
    var body: some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .foregroundStyle(.primary.opacity(!isEnabled ? 0.35 : faint ? 0.45 : 1))
            .frame(width: side, height: side)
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

/// A tick for rows that can be selected, such as songs to add.
struct SelectionMark: View {
    @Environment(\.appTheme) private var theme
    let isSelected: Bool
    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3).foregroundStyle(isSelected ? theme.accent : theme.secondary)
    }
}

struct SectionTitle: View {
    let title: String
    var body: some View {
        Text(title).font(.title3.weight(.bold)).frame(maxWidth: .infinity, alignment: .leading)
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
