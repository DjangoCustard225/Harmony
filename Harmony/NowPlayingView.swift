import SwiftUI
import HarmonyCore

enum PlayerPanel: Equatable, Identifiable {
    case lyrics, queue
    var id: Self { self }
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
    /// The lyrics or queue: a sheet in one column, and in place of the artwork in two panes.
    @State private var panel: PlayerPanel?
    @State private var hasPanes = false
    /// Whether the queue is built into the player, without a sheet of its own.
    @State private var queueInline = false
    @State private var artistError: String?

    var body: some View {
        GeometryReader { geometry in
            let fold = fold(in: geometry), panes = panes(in: geometry.size, fold: fold)
            let spacious = fold == nil && geometry.size.width >= 600 && geometry.size.height >= 600
            ZStack {
                if spacious { QuietPlayerBackdrop() } else { PlayerBackdrop() }
                if let song = interface.current {
                    if spacious, panes != nil {
                        beside(song, size: geometry.size)
                    } else if spacious {
                        centered(song, size: geometry.size)
                    } else if let panes {
                        wide(song, panes)
                    } else {
                        column(song, size: geometry.size)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .modifier(PlayerSurfaceMotion(motion: motion, reduceMotion: reduceMotion))
            .onAppear { motion.resize(height: geometry.size.height) }
            .onChange(of: geometry.size.height) { _, height in motion.resize(height: height) }
            .onChange(of: panes != nil, initial: true) { _, value in hasPanes = value }
            .onChange(of: spacious && panes != nil, initial: true) { _, value in queueInline = value }
        }
        .contentShape(Rectangle())
        .onChange(of: reduceMotion) { _, _ in motion.interrupt() }
        .onChange(of: panel) { _, panel in
            if panel != nil { motion.interrupt() }
        }
        .onDisappear { motion.stop() }
        .task {
            guard let request = store.playerPanelRequest else { return }
            store.playerPanelRequest = nil
            // A sheet can only open once the player has finished sliding in.
            if !hasPanes { try? await Task.sleep(for: .milliseconds(500)) }
            panel = request
        }
        // "Go to" in the song's menu.
        .onChange(of: store.pageRequest) { _, page in if page != nil { close() } }
        // The queue sheet presents its own.
        .songPrompts(isActive: queueInline || panel != .queue)
        .accessibilityAction(.escape) { close() }
        .accessibilityAction(named: Text("Close player")) { close() }
        .accessibilityAction(named: Text("Show lyrics")) { showPanel(.lyrics) }
        .accessibilityAction(named: Text("Show queue")) { showPanel(.queue) }
        .sheet(
            // Unfolding or turning the device moves an open panel between the sheet and the pane.
            item: Binding(get: { hasPanes ? nil : panel }, set: { if !hasPanes { panel = $0 } })
        ) { sheet in
            Group {
                switch sheet {
                case .lyrics: LyricsView()
                case .queue: PlayerQueueSheet()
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

    /// Where the screen folds, reported only while an iPhone Duo is partly folded.
    private func fold(in geometry: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return geometry.reservedRegions(kind: .division).first?.frame
    }

    private func panes(in size: CGSize, fold: CGRect?) -> PlayerLayout.Panes? {
        let insets = safeAreaInsets
        return PlayerLayout(
            safeArea: CGRect(
                x: insets.leading, y: insets.top + 4, width: max(0, size.width - insets.leading - insets.trailing),
                height: max(0, size.height - insets.top - insets.bottom - 16)), fold: fold
        ).panes
    }

    /// Artwork above the controls.
    private func column(_ song: Song, size: CGSize) -> some View {
        let bodyHeight = max(0, size.height - safeAreaInsets.top - safeAreaInsets.bottom - 80)
        let controlsHeight = metadataHeight + 44 + 72 + 36 + (interface.error == nil ? 0 : playbackErrorHeight + 12)
        let room = size.width - 24 - safeAreaInsets.leading - safeAreaInsets.trailing
        return ZStack(alignment: .bottom) {
            VStack(spacing: 12) {
                artwork(song, side: max(0, min(640, room, bodyHeight - controlsHeight)))
                controls(song)
            }
            .frame(minHeight: bodyHeight, alignment: .top)
            .padding(.horizontal, 12).padding(.top, safeAreaInsets.top + 4)
            .padding(.bottom, safeAreaInsets.bottom + 76)
            .frame(maxWidth: 664).frame(maxWidth: .infinity)
            bottomControls
                .padding(.horizontal, 20).frame(maxWidth: 664)
                .frame(maxWidth: .infinity)
                .padding(.bottom, safeAreaInsets.bottom + 12)
        }
        .padding(.leading, safeAreaInsets.leading).padding(.trailing, safeAreaInsets.trailing)
    }

    /// Artwork, lyrics or the queue beside the controls, or above them on a phone folded on a table.
    /// The controls stay where they are when the lyrics open.
    private func wide(_ song: Song, _ panes: PlayerLayout.Panes) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            Group {
                switch panel {
                case .lyrics: LyricsView(embedded: true)
                case .queue: PlayerQueueSheet(embedded: true)
                case nil:
                    artwork(song, side: min(640, panes.content.width - 24, panes.content.height - 24))
                }
            }
            .transition(.opacity)
            .frame(width: panes.content.width, height: panes.content.height)
            .clipShape(RoundedRectangle(cornerRadius: panel == nil ? 0 : 24, style: .continuous))
            .offset(x: panes.content.minX, y: panes.content.minY)
            VStack(spacing: 12) {
                controls(song)
                bottomControls
            }
            .frame(maxWidth: 520)
            .frame(width: panes.controls.width, height: panes.controls.height)
            .offset(x: panes.controls.minX, y: panes.controls.minY)
        }
    }

    /// iPad and iPhone Duo's inner screen held upright: the artwork above the controls.
    private func centered(_ song: Song, size: CGSize) -> some View {
        let insets = safeAreaInsets
        let height = size.height - insets.top - insets.bottom, width = size.width - insets.leading - insets.trailing
        let side = max(0, min(640, width * 0.78, height - 440))
        return ZStack(alignment: .top) {
            VStack(spacing: 32) {
                artwork(song, side: side)
                VStack(spacing: 24) {
                    heading(song, compact: false)
                    playback
                    panelButtons(open: nil)
                }.frame(width: max(side, min(width - 48, 420)))
            }
            .buttonStyle(.plain).foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            closeHandle
        }
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .padding(.top, insets.top).padding(.bottom, insets.bottom)
    }

    /// The same screens on their side: the artwork, with the song and its controls beside it. Opening
    /// the lyrics or queue makes room for them between the title and the controls.
    private func beside(_ song: Song, size: CGSize) -> some View {
        let insets = safeAreaInsets, margin: CGFloat = 40, gap: CGFloat = 56
        let height = size.height - insets.top - insets.bottom, width = size.width - insets.leading - insets.trailing
        let side = max(0, min((width - 2 * margin - gap) / 2, height - 2 * margin))
        return ZStack(alignment: .top) {
            HStack(spacing: gap) {
                artwork(song, side: side)
                VStack(spacing: panel == nil ? 28 : 16) {
                    heading(song, compact: panel != nil)
                    if let panel {
                        panelContent(panel)
                            .frame(maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .transition(.opacity)
                    }
                    playback
                    panelButtons(open: panel)
                }
                .buttonStyle(.plain).foregroundStyle(.white)
                .frame(width: side).frame(maxHeight: panel == nil ? nil : height - 2 * margin)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            closeHandle
        }
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .padding(.top, insets.top).padding(.bottom, insets.bottom)
    }

    @ViewBuilder private func panelContent(_ panel: PlayerPanel) -> some View {
        switch panel {
        case .lyrics: LyricsView(embedded: true)
        case .queue:
            // For Song Info, which opens as a page.
            NavigationStack {
                PlayerQueueView(embedded: true, onSelect: {})
                    .containerBackground(.clear, for: .navigation)
                    .toolbarVisibility(.hidden, for: .navigationBar)
            }
        }
    }

    /// The song's title, artist and menu on the larger screens.
    private func heading(_ song: Song, compact: Bool) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: compact ? 1 : 4) {
                Text(song.title).font(compact ? .title2.weight(.bold) : .largeTitle.weight(.bold))
                    .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.8)
                Button {
                    openArtist(song)
                } label: {
                    Text(song.artistName).font(compact ? .body : .title2).foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }.accessibilityHint("Open artist page")
            }.frame(maxWidth: .infinity, alignment: .leading)
            SongMenu(song: song, showsFileActions: false)
                .frame(width: 44, height: 44).background(.white.opacity(0.12), in: .circle)
        }
    }

    /// The seek bar and playback buttons on the larger screens.
    private var playback: some View {
        VStack(spacing: 20) {
            PlayerSeekView(timesBelow: true)
            HStack(spacing: 0) {
                sideButton("shuffle", label: "Shuffle", on: interface.queue.shuffled) { player.toggleShuffle() }
                Spacer(minLength: 0)
                skipButton("backward.fill", label: "Previous song") { player.previous() }
                Spacer(minLength: 0)
                Button {
                    player.toggle()
                } label: {
                    ZStack {
                        Circle().fill(.white)
                        if interface.buffering {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: interface.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30)).foregroundStyle(.black)
                                .offset(x: interface.isPlaying ? 0 : 2)
                        }
                    }.frame(width: 76, height: 76).contentShape(.circle)
                }
                .accessibilityLabel(interface.isPlaying || interface.buffering ? "Pause" : "Play").hoverEffect(.lift)
                Spacer(minLength: 0)
                skipButton("forward.fill", label: "Next song") { player.next() }
                Spacer(minLength: 0)
                sideButton(
                    interface.queue.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat",
                    on: interface.queue.repeatMode != .off
                ) { player.cycleRepeat() }
                .accessibilityValue(interface.queue.repeatMode.rawValue)
            }
            playbackError
        }
    }

    private var closeHandle: some View {
        Button {
            close()
        } label: {
            Capsule().fill(.white.opacity(0.4)).frame(width: 44, height: 5)
                .frame(width: 88, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Close player").hoverEffect()
    }

    private func skipButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 28)).frame(width: 60, height: 60)
                .contentShape(Rectangle())
        }.accessibilityLabel(label).hoverEffect()
    }

    /// Shuffle or repeat, on a pale circle while it's on.
    private func sideButton(_ symbol: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.white.opacity(on ? 1 : 0.6))
                .frame(width: 44, height: 44).background(.white.opacity(on ? 0.2 : 0), in: .circle)
                .contentShape(.circle)
        }.accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : []).hoverEffect()
    }

    private func panelButtons(open: PlayerPanel?) -> some View {
        HStack(spacing: 12) {
            panelButton("Lyrics", symbol: "quote.bubble", value: .lyrics, open: open)
            panelButton("Queue", symbol: "list.bullet", value: .queue, open: open)
        }
    }

    private func panelButton(_ title: String, symbol: String, value: PlayerPanel, open: PlayerPanel?) -> some View {
        let selected = open == value
        return Button {
            showPanel(value)
        } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.white.opacity(selected ? 1 : 0.12), in: .capsule).contentShape(.capsule)
        }.accessibilityAddTraits(selected ? .isSelected : []).hoverEffect()
    }

    private func showPanel(_ value: PlayerPanel?) {
        // One column shows a sheet, which has its own animation.
        withAnimation(hasPanes ? .smooth(duration: 0.35) : nil) { panel = hasPanes && panel == value ? nil : value }
    }

    private func artwork(_ song: Song, side: CGFloat) -> some View {
        ArtworkView(id: song.coverArt, size: 1200, cornerRadius: Theme.playerArtworkCornerRadius)
            .frame(width: max(0, side), height: max(0, side))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    }

    @ViewBuilder private func controls(_ song: Song) -> some View {
        PlayerSeekView()
        VStack(spacing: 4) {
            Button {
                openArtist(song)
            } label: {
                Text(song.artistName).font(hasPanes ? .title3 : .body).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }.buttonStyle(.plain).accessibilityHint("Open artist page")
            Text(song.title).font(hasPanes ? .title2.weight(.bold) : .headline.weight(.bold)).lineLimit(2)
            if let albumName = song.album, !albumName.isEmpty {
                Button {
                    if let destination = store.album(song.albumId) ?? Album(song: song) {
                        open(.album(destination))
                    }
                } label: {
                    Text(albumName).font(hasPanes ? .title3 : .body).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }.buttonStyle(.plain).disabled(song.albumId == nil)
                    .accessibilityHint("Open album page")
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .frame(height: hasPanes ? metadataHeight * 1.3 : metadataHeight)
        transportControls
        playbackError
    }

    @ViewBuilder private var playbackError: some View {
        if let error = interface.error {
            VStack(spacing: 6) {
                Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
                Button("Retry playback", systemImage: "arrow.clockwise") { player.retry() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 32) {
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 24)).frame(width: 56, height: 56)
            }.accessibilityLabel("Previous song")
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
            }.accessibilityLabel("Next song")
        }.buttonStyle(.plain).foregroundStyle(.white).frame(maxWidth: .infinity)
    }

    private var bottomControls: some View {
        HStack(spacing: 24) {
            Button {
                showPanel(.lyrics)
            } label: {
                Text("LYRICS")
                    .font(.caption.weight(.semibold)).tracking(2.4)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white.opacity(hasPanes && panel == .lyrics ? 1 : 0.8))
            .accessibilityLabel("Lyrics").accessibilityHint("Open lyrics")
            .accessibilityAddTraits(hasPanes && panel == .lyrics ? .isSelected : [])
            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: interface.queue.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(interface.queue.repeatMode == .off ? .white.opacity(0.7) : theme.accent)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Repeat").accessibilityValue(interface.queue.repeatMode.rawValue)
            Button {
                showPanel(.queue)
            } label: {
                Text("QUEUE")
                    .font(.caption.weight(.semibold)).tracking(2.4)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white.opacity(hasPanes && panel == .queue ? 1 : 0.8))
            .accessibilityLabel("Queue").accessibilityHint("Open play queue")
            .accessibilityAddTraits(hasPanes && panel == .queue ? .isSelected : [])
        }.buttonStyle(.plain).frame(maxWidth: 300)
    }

    private func close() { onClose(0) }

    /// Closes the player, then the current tab slides the page in.
    private func open(_ page: LibraryPage) {
        store.pageRequest = page
        close()
    }

    private func openArtist(_ song: Song) {
        guard let artist = store.artistPage(for: song) else {
            artistError = "This song has no artist metadata."
            return
        }
        open(.artist(artist))
    }
}
