import HarmonyCore
import SwiftUI

/// The current song's lyrics, read as the song starts, so they're ready when they open.
@MainActor @Observable
final class LyricsModel {
    private(set) var versions: [StructuredLyrics] = []
    var selection = 0 { didSet { edition += 1 } }
    /// Goes up whenever `lyrics` changes, so views needn't compare every line.
    private(set) var edition = 0

    var lyrics: StructuredLyrics? { versions.indices.contains(selection) ? versions[selection] : nil }

    func load(from store: AppStore) {
        let latest = store.player.current.flatMap { store.library?.lyrics(for: $0) } ?? []
        // Changes elsewhere in the library leave open lyrics where they are.
        guard latest != versions else { return }
        versions = latest
        selection = 0
    }
}

struct LyricsView: View {
    let model: LyricsModel
    /// The lyrics keep their place in the song behind the artwork too, so opening them has nothing left to
    /// lay out or scroll. They only animate while they show.
    let isVisible: Bool
    @Environment(AppStore.self) private var store
    @State private var isScrolled = false

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .topTrailing) { versionMenu }
    }

    @ViewBuilder private var content: some View {
        if let lyrics = model.lyrics {
            if lyrics.synced {
                SyncedLyrics(
                    lyrics: lyrics, edition: model.edition, isVisible: isVisible, player: store.player,
                    isScrolled: $isScrolled
                )
                .topFade(isScrolled)
            } else {
                plain(lyrics)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
                Text("No lyrics available").font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
        }
    }

    private func plain(_ lyrics: StructuredLyrics) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(lyrics.line.indices, id: \.self) { index in
                    let text = lyrics.line[index].value
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // An empty line is a pause between verses.
                        Color.clear.frame(height: 12).accessibilityHidden(true)
                    } else {
                        Text(text).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NowPlayingView.panelMargin).padding(.top, 24).padding(.bottom, 80)
        }
        .scrollIndicators(.never).id(model.edition)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentOffset.y > 4
        } action: {
            isScrolled = $1
        }
        .topFade(isScrolled)
    }

    @ViewBuilder private var versionMenu: some View {
        if model.versions.count > 1 {
            @Bindable var model = model
            Menu {
                Picker("Lyrics version", selection: $model.selection) {
                    ForEach(model.versions.indices, id: \.self) { index in
                        Text("Lyrics · \(model.versions[index].synced ? "Synced" : "Text") · \(index + 1)").tag(index)
                    }
                }
            } label: {
                Image(systemName: "globe").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).glassEffect(.regular.interactive(), in: .circle)
            }.accessibilityLabel("Choose lyrics version")
        }
    }
}
