import HarmonyCore
import SwiftUI

/// The controls under an album, playlist or artist heading, laid out like Apple Music's: a round
/// shuffle button, a wide white Play button and a round `trailing` button, all Liquid Glass.
struct PlaybackButtons<Trailing: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(\.roomyLayout) private var roomy
    let songs: [Song]
    var alignment = HorizontalAlignment.center
    /// The round button on the right, such as a `FavoriteCircle`.
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let playable = songs.contains { store.isDownloaded($0.id) }
        HStack(spacing: 14) {
            Group {
                Button {
                    store.player.shuffle(songs)
                } label: {
                    FlatCircle(symbol: "shuffle")
                }
                .accessibilityLabel("Shuffle")
                Button {
                    store.player.play(songs)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                        Text("Play")
                    }
                    // Cut out of the white, down to the page.
                    .font(.headline).foregroundStyle((theme.cover ?? .black).opacity(playable ? 1 : 0.6))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 160, height: FlatCircle.side(roomy: roomy))
                    .background(.white.opacity(playable ? 1 : 0.35), in: .capsule)
                    .contentShape(.capsule)
                }
            }
            // Nothing to play yet; the trailing button stays available, for example on an empty playlist.
            .disabled(!playable)
            trailing
        }
        .buttonStyle(FlatButtonStyle())
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    }
}

/// A round button face with a symbol, beside the Play button of an album or playlist. It's flat and only a little
/// lighter than the page, as in Apple Music.
struct FlatCircle: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.roomyLayout) private var roomy
    let symbol: String
    static func side(roomy: Bool) -> CGFloat { roomy ? 48 : 52 }
    var body: some View {
        let side = Self.side(roomy: roomy)
        Image(systemName: symbol).font(.title3.weight(.semibold)).imageScale(.medium)
            .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.35))
            .frame(width: side, height: side)
            .background(.primary.opacity(0.08), in: .circle)
            .overlay { Circle().strokeBorder(.primary.opacity(0.025)) }
            .contentShape(.circle)
    }
}

/// Dims a flat button and lets it give way a little while it's pressed.
private struct FlatButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label.opacity(pressed ? 0.7 : 1).scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .animation(
                pressed ? .easeOut(duration: 0.1) : .spring(response: 0.35, dampingFraction: 0.7), value: pressed)
    }
}

/// A round Liquid Glass button face with a symbol, beside the Play button of an artist. Glass ignores
/// `opacity`, so a disabled button dims its symbol.
struct GlassCircle: View {
    @Environment(\.isEnabled) private var isEnabled
    let symbol: String
    let side: CGFloat
    var faint = false
    var body: some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .foregroundStyle(.primary.opacity(!isEnabled ? 0.35 : faint ? 0.45 : 1))
            .frame(width: side, height: side)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
    }
}

/// A row of choices like the one under the search field while searching, for pages without a search field.
/// The system draws its own picker in glass only there. Choices can be tapped or slid between.
struct GlassPicker<Value: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    /// The choice under a finger that hasn't been lifted yet. It lets go by itself when iOS takes the touch over.
    @GestureState private var touched: Value?

    var body: some View {
        let shown = touched ?? selection
        GeometryReader { geometry in
            let width = geometry.size.width / CGFloat(max(1, options.count))
            ZStack(alignment: .leading) {
                Capsule().fill(colorScheme == .dark ? Color.black.opacity(0.78) : Color.black.opacity(0.11))
                    .frame(width: width)
                    .offset(x: width * CGFloat(options.firstIndex(of: shown) ?? 0))
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        Text(label(option)).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            .minimumScaleFactor(0.7).frame(width: width).frame(maxHeight: .infinity)
                            .accessibilityAddTraits(option == selection ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { selection = option }
                    }
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12), value: shown)
            .contentShape(.capsule)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touched) { value, touched, _ in touched = option(at: value.location.x, width: width) }
                    .onEnded { selection = option(at: $0.location.x, width: width) })
        }
        .padding(4).frame(height: 36).frame(maxWidth: 710).glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: shown)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func option(at x: CGFloat, width: CGFloat) -> Value {
        options[min(options.count - 1, max(0, Int(x / max(1, width))))]
    }
}

/// "12 songs · 48 min" under an album or playlist.
enum SongSummary {
    static func text(_ songs: [Song]) -> String {
        guard !songs.isEmpty else { return "No songs" }
        let duration = TimeLabel.duration(songs.reduce(0) { $0 + ($1.duration ?? 0) })
        return "\(counted(songs.count, "song")) · \(duration)"
    }

    /// The same in full: "12 songs, 1 hour 8 minutes".
    static func long(_ songs: [Song]) -> String {
        guard !songs.isEmpty else { return "No songs" }
        let seconds = Double(songs.reduce(0) { $0 + ($1.duration ?? 0) })
        let minutes = max(1, Int((seconds / 60).rounded()))
        let parts = [(minutes / 60, "hour"), (minutes % 60, "minute")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }
        return "\(counted(songs.count, "song")), \(parts.joined(separator: " "))"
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
        Text(title).font(.sectionTitle).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One fact about a song or a group of them, such as its genre. Left out when there's nothing to show.
struct InfoRow: View {
    let label: String
    let value: String?
    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }
    var body: some View {
        if let value, !value.isEmpty {
            LabeledContent(label) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
        }
    }
}

/// Centered empty page that says where music comes from, with a direct way to import some.
struct LibraryEmptyState: View {
    @Environment(AppStore.self) private var store
    let title: String
    let symbol: String
    var body: some View {
        if !store.isLibraryLoaded {
            LibraryLoadingIndicator()
        } else if store.library == nil {
            ContentUnavailableView(
                "Library Unavailable", systemImage: "exclamationmark.triangle",
                description: Text("Harmony couldn’t open your music. Close the app and open it again."))
        } else {
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } description: {
                Text("Import songs from Files, or link a folder in Browse.")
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
            if store.showsLibraryProgress {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Importing…")
                }
            } else {
                Label("Import Music", systemImage: "plus")
            }
        }
        .buttonStyle(.glass).controlSize(.large)
        .disabled(store.libraryBusy)
    }
}

/// Dims what's pressed, as the plain style does, and lights it up again quickly. The plain style takes its time, so
/// what a finger touches first stays dim while the page scrolls.
struct CardButtonStyle: ButtonStyle {
    /// Off for what has a long-press menu. iOS takes a picture of it as the finger lands, and still shows that
    /// one, dimmed, half a second after the page has started to scroll.
    var dims = true

    func makeBody(configuration: Configuration) -> some View {
        Pressable(label: configuration.label, pressed: dims && configuration.isPressed)
    }

    private struct Pressable<Label: View>: View {
        let label: Label
        let pressed: Bool
        @Environment(\.isEnabled) private var isEnabled
        var body: some View {
            label.opacity(!isEnabled ? 0.5 : pressed ? 0.75 : 1)
                .animation(pressed ? nil : .easeOut(duration: 0.15), value: pressed)
        }
    }
}

extension ButtonStyle where Self == CardButtonStyle {
    static var card: Self { Self() }
}
