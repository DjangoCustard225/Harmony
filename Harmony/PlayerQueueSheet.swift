import SwiftUI
import HarmonyCore

struct PlayerQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
    var body: some View {
        NavigationStack {
            PlayerQueueView(onSelect: { dismiss() })
                .background(AppBackground())
                .scrollContentBackground(.hidden)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: 20).accessibilityHidden(true)
                }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .navigationTitle("Queue").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !interface.queue.upcoming.isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Clear") { store.player.clearUpNext() }.accessibilityLabel("Clear Up Next")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
                }
        }
        .songPrompts()
    }
}

private struct PlayerQueueView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
    private var player: PlayerStore { store.player }
    let onSelect: () -> Void
    var body: some View {
        let queue = interface.queue
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(queue.upcoming.isEmpty ? "Up next" : "\(counted(queue.upcoming.count, "song")) up next")
                        .font(.caption).foregroundStyle(theme.secondary)
                    Spacer()
                    Button {
                        player.toggleShuffle()
                    } label: {
                        Label("Shuffle", systemImage: "shuffle").font(.subheadline.weight(.semibold))
                            .foregroundStyle(queue.shuffled ? .black : .white)
                            .padding(.horizontal, 14).frame(height: 36)
                            .glassEffect(
                                queue.shuffled ? .regular.tint(.white).interactive() : .regular.interactive(),
                                in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .disabled(interface.current == nil)
                    .accessibilityValue(queue.shuffled ? "On" : "Off")
                }
                .padding(.bottom, 8)
                if let song = interface.current {
                    HStack(spacing: 10) {
                        ArtworkView(id: song.coverArt, size: 192).frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title).font(.headline).foregroundStyle(theme.accent).lineLimit(2)
                            Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                        Spacer()
                        PlayingIndicator()
                    }.padding(.vertical, 4)
                    Divider().overlay(theme.border).padding(.vertical, 8)
                }
                if queue.upcoming.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "music.note.list").font(.title2)
                            .foregroundStyle(theme.secondary).padding(.bottom, 4)
                        Text("Nothing up next").font(.headline)
                        Text("Choose Play Next or Add to Queue from any song’s menu.")
                            .font(.subheadline).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 32).accessibilityElement(children: .combine)
                } else {
                    // Positions in the queue identify rows, since a song can be queued more than once.
                    ForEach(Array(zip(queue.upcoming.indices, queue.upcoming)), id: \.0) { index, song in
                        VStack(spacing: 0) {
                            SongRow(
                                song: song,
                                removal: SongRemoval(title: "Remove from Queue") { player.removeFromUpNext(at: index) }
                            ) {
                                player.select(index)
                                onSelect()
                            }
                            Divider().overlay(theme.border)
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }.scrollIndicators(.never).scrollEdgeEffectStyle(.soft, for: .all)
    }
}
