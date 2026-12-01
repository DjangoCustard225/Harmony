import SwiftUI
import HarmonyCore

private enum PlayerSheet: Equatable, Identifiable {
    case lyrics, queue
    case album(Album)
    case artist(Artist)
    var id: String {
        switch self {
        case .lyrics: "lyrics"
        case .queue: "queue"
        case .album(let album): "album:\(album.id)"
        case .artist(let artist): "artist:\(artist.id)"
        }
    }
}

struct NowPlayingView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
    private var player: PlayerStore { store.player }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let safeAreaInsets: EdgeInsets
    let motion: PlayerDismissalMotion
    let onClose: (CGFloat) -> Void
    @ScaledMetric(relativeTo: .body) private var metadataHeight: CGFloat = 94
    @ScaledMetric(relativeTo: .caption) private var playbackErrorHeight: CGFloat = 76
    @State private var presentedSheet: PlayerSheet?
    @State private var artistError: String?

    var body: some View {
        GeometryReader { geometry in
            let bodyHeight = max(0, geometry.size.height - safeAreaInsets.top - safeAreaInsets.bottom - 80)
            let controlsHeight = metadataHeight + 44 + 72 + 36 + (interface.error == nil ? 0 : playbackErrorHeight + 12)
            let width = max(0, min(640, geometry.size.width - 24, bodyHeight - controlsHeight))
            ZStack(alignment: .bottom) {
                PlayerBackdrop()
                Group {
                    if let song = interface.current {
                        VStack(spacing: 12) {
                            ArtworkView(id: song.coverArt, size: 1200, cornerRadius: Theme.playerArtworkCornerRadius)
                                .frame(width: width, height: width)
                                .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                            PlayerSeekView()
                            VStack(spacing: 4) {
                                Button {
                                    openArtist(song)
                                } label: {
                                    Text(song.artistName).font(.body).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                                }.buttonStyle(.plain).accessibilityHint("Open artist page")
                                Text(song.title).font(.headline.weight(.bold)).lineLimit(2)
                                if let albumName = song.album, !albumName.isEmpty {
                                    Button {
                                        if let destination = store.album(song.albumId) ?? Album(song: song) {
                                            presentedSheet = .album(destination)
                                        }
                                    } label: {
                                        Text(albumName).font(.body).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                    }.buttonStyle(.plain).disabled(song.albumId == nil)
                                        .accessibilityHint("Open album page")
                                }
                            }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
                                .frame(height: metadataHeight)
                            transportControls
                            if let error = interface.error {
                                VStack(spacing: 6) {
                                    Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
                                    Button("Retry playback", systemImage: "arrow.clockwise") { player.retry() }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }.frame(minHeight: bodyHeight, alignment: .top)
                            .padding(.horizontal, 12).padding(.top, safeAreaInsets.top + 4)
                            .padding(.bottom, safeAreaInsets.bottom + 76)
                            .frame(maxWidth: 664).frame(maxWidth: .infinity)
                    }
                }
                bottomControls
                    .padding(.horizontal, 20).frame(maxWidth: 664)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, safeAreaInsets.bottom + 12)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .modifier(PlayerSurfaceMotion(motion: motion, reduceMotion: reduceMotion))
            .onAppear { motion.resize(height: geometry.size.height) }
            .onChange(of: geometry.size.height) { _, height in motion.resize(height: height) }
        }
        .contentShape(Rectangle())
        .onChange(of: reduceMotion) { _, _ in motion.interrupt() }
        .onChange(of: presentedSheet) { _, sheet in
            if sheet != nil { motion.interrupt() }
        }
        .onDisappear { motion.stop() }
        .accessibilityAction(.escape) { close() }
        .accessibilityAction(named: Text("Close player")) { close() }
        .accessibilityAction(named: Text("Show lyrics")) { presentedSheet = .lyrics }
        .accessibilityAction(named: Text("Show queue")) { presentedSheet = .queue }
        .sheet(item: $presentedSheet) { sheet in
            Group {
                switch sheet {
                case .lyrics: LyricsView()
                case .queue: PlayerQueueSheet()
                case .album(let album): PlayerDetailSheet { AlbumDetailView(album: album) }
                case .artist(let artist): PlayerDetailSheet { ArtistDetailView(artist: artist) }
                }
            }.environment(store).environmentObject(player).presentationDragIndicator(.visible)
        }
        .alert(
            "Artist unavailable",
            isPresented: Binding(get: { artistError != nil }, set: { if !$0 { artistError = nil } })
        ) {
            Button("OK", role: .cancel) { artistError = nil }
        } message: {
            Text(artistError ?? "")
        }
    }

    private var transportControls: some View {
        HStack(spacing: 32) {
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 24)).frame(width: 56, height: 56)
            }.accessibilityLabel("Previous track")
            Button {
                player.toggle()
            } label: {
                ZStack {
                    Circle().fill(.black.opacity(0.32)).frame(width: 64, height: 64)
                    if interface.buffering {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: interface.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 25, weight: .semibold)).offset(x: interface.isPlaying ? 0 : 2)
                    }
                }.frame(width: 72, height: 72)
            }.accessibilityLabel(interface.isPlaying || interface.buffering ? "Pause" : "Play")
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.end.fill").font(.system(size: 24)).frame(width: 56, height: 56)
            }.accessibilityLabel("Next track")
        }.buttonStyle(.plain).foregroundStyle(.white).frame(maxWidth: .infinity)
    }

    private var bottomControls: some View {
        HStack(spacing: 16) {
            Button {
                presentedSheet = .lyrics
            } label: {
                Text("LYRICS")
                    .font(.caption.weight(.semibold)).tracking(2.4)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white.opacity(0.8))
            .accessibilityLabel("Lyrics").accessibilityHint("Open lyrics")
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle").font(.title3)
                    .foregroundStyle(interface.queue.shuffled ? theme.accent : .white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Shuffle").accessibilityValue(interface.queue.shuffled ? "On" : "Off")
            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: interface.queue.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(interface.queue.repeatMode == .off ? .white.opacity(0.7) : theme.accent)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Repeat").accessibilityValue(interface.queue.repeatMode.rawValue)
            Button {
                presentedSheet = .queue
            } label: {
                Text("QUEUE")
                    .font(.caption.weight(.semibold)).tracking(2.4)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white.opacity(0.8))
            .accessibilityLabel("Queue").accessibilityHint("Open play queue")
        }.buttonStyle(.plain).frame(maxWidth: 340)
    }

    private func close() { onClose(0) }

    /// The page for the song's artist: the library artist with that name, or else the album's artist.
    private func openArtist(_ song: Song) {
        let named = store.artists.first { $0.name.localizedCaseInsensitiveCompare(song.artistName) == .orderedSame }
        let albumArtist =
            store.artist(song.artistId)
            ?? song.artistId.map { Artist(id: $0, name: song.albumArtist ?? song.artistName) }
        guard let artist = named ?? albumArtist else {
            artistError = "This song has no artist metadata."
            return
        }
        presentedSheet = .artist(artist)
    }
}
