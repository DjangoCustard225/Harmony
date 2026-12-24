import SwiftUI
import HarmonyCore

enum PlayerPanel { case lyrics, queue }

/// The lyrics or queue open inside the player, as in Apple Music: the artwork shrinks into a corner, the
/// title moves beside it and the panel rises into the space below, while the controls stay still.
///
/// Every piece is laid out once, where it ends up. Opening a panel only moves, scales and fades them, so
/// no frame has to build or measure anything.
struct NowPlayingView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface
    @Environment(ArtworkAppearance.self) private var appearance
    private var player: PlayerStore { store.player }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let safeAreaInsets: EdgeInsets
    let onClose: (CGFloat) -> Void
    @ScaledMetric(relativeTo: .title3) private var scaledHeadingHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 18.25
    @ScaledMetric(relativeTo: .caption) private var playbackErrorHeight: CGFloat = 76
    @State private var panel: PlayerPanel?
    /// The panel that's open, or the last one, which stays in place while it fades out.
    @State private var shownPanel = PlayerPanel.lyrics
    /// Whether the last change went straight from one panel to the other.
    @State private var switching = false
    /// Whether the panels exist. They're made once the player has slid in, ready to open.
    @State private var panelsReady = false
    /// Whether the panels are drawn, if too faintly to see. Drawing them for the first time takes longer than
    /// a frame, so it happens as a finger lands on a button and not while the panel is moving.
    @State private var panelsPrimed = false
    /// Draws both panels for a moment while nothing moves, so new lyrics and songs are ready to be shown.
    @State private var panelsRehearse = false
    @State private var lyrics = LyricsModel()

    private var isOpen: Bool { panel != nil }
    private var tint: Color { Color(appearance.playerTint) }
    private var lowerTint: Color { Color(appearance.playerLowerTint) }
    /// The title and artist on iPhone, whose text stops growing at the largest standard size.
    private var headingHeight: CGFloat { min(72, scaledHeadingHeight) }

    var body: some View {
        GeometryReader { geometry in
            let fold = geometry.fold, panes = panes(in: geometry.size, fold: fold)
            let spacious = geometry.isSpaciousForPlayer
            ZStack {
                if let song = interface.current {
                    if spacious, panes != nil {
                        beside(song, size: geometry.size)
                    } else if let panes {
                        wide(song, panes)
                    } else {
                        if spacious { centered(song, size: geometry.size) } else { column(song, size: geometry.size) }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .contentShape(Rectangle())
        .onChange(of: store.sessionID) { _, _ in
            panel = nil
        }
        .onChange(of: store.playerPanelRequest, initial: true) { _, request in
            guard let request else { return }
            store.playerPanelRequest = nil
            shownPanel = request
            panel = request
        }
        .task {
            // After the player has slid in, so building the panels can't hold that up.
            try? await Task.sleep(for: .milliseconds(600))
            panelsReady = true
        }
        .task(id: "\(isOpen):\(panelsReady):\(lyrics.edition)") {
            panelsRehearse = false
            guard !isOpen, panelsReady, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            panelsRehearse = true
            guard (try? await Task.sleep(for: .seconds(0.3))) != nil else { return }
            // Nothing invisible is left to draw after that.
            panelsRehearse = false
            panelsPrimed = false
        }
        .task(id: "\(store.sessionID):\(interface.currentID ?? "")") { lyrics.load(from: store) }
        .task(id: interface.queue.upcoming.first?.coverArt) {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            await PlayerArtwork.prepare(interface.queue.upcoming.first?.coverArt, in: store)
        }
        // Pages chosen from a song's menu open underneath.
        .onChange(of: store.pageRequest) { _, page in if page != nil { close() } }
        .songPrompts()
        .accessibilityAction(.escape) { close() }
        .accessibilityAction(named: Text("Close player")) { close() }
        .accessibilityAction(named: Text("Show lyrics")) { if panel != .lyrics { toggle(.lyrics) } }
        .accessibilityAction(named: Text("Show queue")) { if panel != .queue { toggle(.queue) } }
    }

    private func panes(in size: CGSize, fold: CGRect?) -> PlayerLayout.Panes? {
        let insets = safeAreaInsets
        return PlayerLayout(
            safeArea: CGRect(
                x: insets.leading, y: insets.top + 4, width: max(0, size.width - insets.leading - insets.trailing),
                height: max(0, size.height - insets.top - insets.bottom - 16)), fold: fold
        ).panes
    }

    // MARK: Layouts

    /// iPhone held upright, laid out like Apple Music: the controls sit at fixed heights above the bottom edge
    /// and the artwork fills what's left. The queue opens above the
    /// progress bar. Lyrics take the whole screen, and the controls return once they close.
    private func column(_ song: Song, size: CGSize) -> some View {
        let insets = safeAreaInsets, available = size.width - insets.leading - insets.trailing
        let width = min(480, available), left = insets.leading + (available - width) / 2
        let margin: CGFloat = 32, content = width - 2 * margin, thumbnail: CGFloat = 72
        // Each row by its middle, counted up from the bottom one.
        let bottomRow = size.height - max(insets.bottom, 20) - 32, volume = bottomRow - 52
        let transport = bottomRow - 137 - (interface.error == nil ? 0 : playbackErrorHeight + 12)
        let seek = transport - 84.5, title = seek - 60
        let top = insets.top + 33, room = max(0, title - headingHeight / 2 - top)
        let full = max(0, min(width - 48, room - 16)), extra = max(0, room - full - 40) / 2
        let corner = PlayerArtwork.Corner(
            side: thumbnail,
            offset: CGSize(width: margin + (thumbnail - width) / 2, height: (thumbnail - full) / 2 - extra))
        let panelTop = top + thumbnail + 15
        let lyricsHeight = max(0, size.height - panelTop + Self.panelFade)
        let queueHeight = max(0, seek - 22 - panelTop + Self.panelFade), showsLyrics = panel == .lyrics
        return ZStack(alignment: .topLeading) {
            Color.clear
            panels(showsModes: true, queueHeight: queueHeight)
                .modifier(
                    PanelMotion(
                        isOpen: isOpen, primed: panelsPrimed || panelsRehearse, travel: full * 0.8,
                        reduceMotion: reduceMotion)
                )
                .frame(width: content + 2 * Self.panelMargin, height: lyricsHeight)
                .mask(alignment: .top) {
                    PanelFade().frame(height: shownPanel == .queue ? queueHeight : lyricsHeight)
                        .animation(switching ? move : nil, value: shownPanel)
                }
                .offset(x: left + margin - Self.panelMargin, y: panelTop - Self.panelFade)
            PlayerArtwork(
                id: song.coverArt, raised: interface.isPlaying || interface.buffering,
                corner: corner, isOpen: isOpen
            )
            .frame(width: full, height: full).offset(x: left + (width - full) / 2, y: top + extra)
            closeButton(side: thumbnail).offset(x: left + margin, y: top)
            headings(
                song, roomy: false, width: content, inset: thumbnail + 12, height: headingHeight,
                closedAt: title - headingHeight / 2, openAt: top + (thumbnail - headingHeight) / 2
            ).offset(x: left + margin)
            ZStack(alignment: .top) {
                Color.clear.allowsHitTesting(false)
                PlayerSeekView().offset(y: seek - 22)
                VStack(spacing: 12) {
                    transportControls
                    playbackError
                }.offset(y: transport - 36)
                PlayerVolumeView().offset(y: volume - 22)
                bottomControls.offset(y: bottomRow - 22)
            }
            .frame(width: content)
            // One layer to fade and move. Otherwise every symbol is drawn again at each step of the way.
            .compositingGroup()
            .opacity(showsLyrics ? 0 : 1).animation(fade(in: !showsLyrics, delay: 0.13), value: showsLyrics)
            .allowsHitTesting(!showsLyrics).accessibilityHidden(showsLyrics)
            .geometryGroup()
            .offset(x: left + margin, y: showsLyrics && !reduceMotion ? 40 : 0)
            .animation(move, value: showsLyrics)
            closeHandle(tint, width: 60, height: 4)
                .frame(maxWidth: .infinity).offset(y: insets.top - 7)
        }
        // The controls explain what went wrong and offer another try.
        .onChange(of: interface.error) { _, error in if error != nil, panel == .lyrics { toggle(.lyrics) } }
    }

    /// iPad and iPhone Duo's inner screen held upright: the artwork above the controls, which stay still.
    private func centered(_ song: Song, size: CGSize) -> some View {
        let insets = safeAreaInsets
        let height = size.height - insets.top - insets.bottom, width = size.width - insets.leading - insets.trailing
        let side = max(0, min(640, width * 0.78, height - 440)), content = max(side, min(width - 48, 420))
        let headingHeight: CGFloat = 76, thumbnail = min(96, side)
        let controls: CGFloat = 224 + (interface.error == nil ? 0 : playbackErrorHeight + 12)
        let top = insets.top + max(40, (height - side - 32 - headingHeight - 24 - controls) / 2)
        let headingTop = top + side + 32, controlsTop = headingTop + headingHeight + 24
        let panelTop = top + thumbnail + 16, left = insets.leading + (width - content) / 2
        let corner = PlayerArtwork.Corner(
            side: thumbnail, offset: CGSize(width: (thumbnail - content) / 2, height: (thumbnail - side) / 2))
        return ZStack(alignment: .topLeading) {
            Color.clear
            panels(showsModes: false)
                .modifier(
                    PanelMotion(
                        isOpen: isOpen, primed: panelsPrimed || panelsRehearse, travel: headingTop - top + 36,
                        reduceMotion: reduceMotion)
                )
                .frame(width: content + 2 * Self.panelMargin, height: max(0, controlsTop - panelTop + Self.panelFade))
                .mask { PanelFade() }
                .offset(x: left - Self.panelMargin, y: panelTop - Self.panelFade)
            PlayerArtwork(id: song.coverArt, corner: corner, isOpen: isOpen).frame(width: side, height: side)
                .offset(x: insets.leading + (width - side) / 2, y: top)
            closeButton(side: thumbnail).offset(x: left, y: top)
            headings(
                song, roomy: true, width: content, inset: thumbnail + 16, height: headingHeight, closedAt: headingTop,
                openAt: top + (thumbnail - headingHeight) / 2
            ).offset(x: left)
            largeControls.frame(width: content, height: controls, alignment: .top).offset(x: left, y: controlsTop)
            closeHandle(.white, width: 44, height: 5)
                .frame(maxWidth: .infinity).offset(y: insets.top)
        }
    }

    /// iPad and iPhone Duo's inner screen on their side: the artwork, with the song and its controls
    /// beside it. The panel opens between the two.
    private func beside(_ song: Song, size: CGSize) -> some View {
        let insets = safeAreaInsets, margin: CGFloat = 40, gap: CGFloat = 56
        let height = size.height - insets.top - insets.bottom, width = size.width - insets.leading - insets.trailing
        let side = max(0, min((width - 2 * margin - gap) / 2, height - 2 * margin))
        let column = height - 2 * margin
        let controls: CGFloat = 224 + (interface.error == nil ? 0 : playbackErrorHeight + 12)
        let heading: CGFloat = 76, closed = max(0, (column - heading - 28 - controls) / 2)
        let left = insets.leading + (width - 2 * side - gap) / 2, top = insets.top + margin
        return ZStack(alignment: .topLeading) {
            Color.clear
            PlayerArtwork(id: song.coverArt).frame(width: side, height: side).offset(
                x: left, y: insets.top + (height - side) / 2)
            ZStack(alignment: .topLeading) {
                Color.clear
                panels(showsModes: false)
                    .modifier(
                        PanelMotion(
                            isOpen: isOpen, primed: panelsPrimed || panelsRehearse, travel: 40,
                            reduceMotion: reduceMotion)
                    )
                    .frame(width: side + 2 * Self.panelMargin, height: max(0, column - controls - heading - 4))
                    .mask { PanelFade() }
                    .offset(x: -Self.panelMargin, y: heading)
                headings(
                    song, roomy: true, width: side, inset: 0, height: heading, closedAt: closed, openAt: 0)
                largeControls.frame(width: side, height: controls, alignment: .top)
                    .offset(y: isOpen ? column - controls : closed + heading + 28)
                    .animation(move, value: isOpen)
            }
            .frame(width: side, height: column).offset(x: left + side + gap, y: top)
            closeHandle(.white, width: 44, height: 5)
                .frame(maxWidth: .infinity).offset(y: insets.top)
        }
    }

    /// iPhone on its side, or an iPhone Duo partly folded: the artwork or a panel in one pane and the
    /// controls in the other.
    private func wide(_ song: Song, _ panes: PlayerLayout.Panes) -> some View {
        let side = max(0, min(640, panes.content.width - 24, panes.content.height - 24))
        let width = min(520, panes.controls.width)
        return ZStack(alignment: .topLeading) {
            Color.clear
            ZStack {
                PlayerArtwork(id: song.coverArt).frame(width: side, height: side)
                    .opacity(isOpen ? 0 : 1).animation(fade(in: !isOpen, delay: 0.1), value: isOpen)
                panels(showsModes: true)
                    .modifier(
                        PanelMotion(
                            isOpen: isOpen, primed: panelsPrimed || panelsRehearse, travel: 24,
                            reduceMotion: reduceMotion)
                    )
                    .mask { PanelFade() }
            }
            .frame(width: panes.content.width, height: panes.content.height)
            .offset(x: panes.content.minX, y: panes.content.minY)
            VStack(spacing: 12) {
                heading(song, compact: false, roomy: false).frame(height: headingHeight).padding(.horizontal, 12)
                PlayerSeekView().padding(.horizontal, 12)
                transportControls
                playbackError
                if panes.controls.height >= 350 { PlayerVolumeView().padding(.horizontal, 12) }
                bottomControls
            }
            .frame(width: width)
            .frame(width: panes.controls.width, height: panes.controls.height)
            .offset(x: panes.controls.minX, y: panes.controls.minY)
        }
    }

    // MARK: Motion

    /// Panels reach past their content on both sides, so nothing in them is cut off.
    static let panelMargin: CGFloat = 16
    /// The height of the fade at the top of a panel, where its content starts.
    static let panelFade: CGFloat = 12

    /// Apple Music's own timing: a spring that settles in about a third of a second without bouncing.
    static let spring = Animation.spring(response: 0.286, dampingFraction: 1)

    private var move: Animation? { reduceMotion ? nil : Self.spring }

    /// What's leaving fades right away; what's arriving waits until it has gone.
    private func fade(in arriving: Bool, delay: Double) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        return arriving ? .easeOut(duration: 0.15).delay(delay) : .easeOut(duration: 0.12).delay(0.03)
    }

    private func prepare() {
        panelsReady = true
        panelsPrimed = true
    }

    private func toggle(_ value: PlayerPanel) {
        switching = panel != nil && panel != value
        panelsReady = true
        if panel == value {
            panel = nil
        } else {
            shownPanel = value
            panel = value
        }
    }

    // MARK: Pieces

    private func panels(showsModes: Bool, queueHeight: CGFloat? = nil) -> some View {
        ZStack(alignment: .top) {
            if panelsReady || isOpen {
                LyricsView(model: lyrics, isVisible: panel == .lyrics).modifier(shows(.lyrics))
                PlayerQueueView(showsModes: showsModes, isVisible: panel == .queue).frame(height: queueHeight).modifier(
                    shows(.queue))
            }
        }.foregroundStyle(.white)
    }

    private func shows(_ value: PlayerPanel) -> PanelVisibility {
        PanelVisibility(
            shown: shownPanel == value, active: panel == value, rehearses: panelsRehearse && !isOpen,
            animates: switching)
    }

    /// The title below the artwork and the smaller one beside it. They travel together, one fading into
    /// the other on the way.
    private func headings(
        _ song: Song, roomy: Bool, width: CGFloat, inset: CGFloat, height: CGFloat, closedAt: CGFloat,
        openAt: CGFloat
    ) -> some View {
        ZStack(alignment: .topTrailing) {
            heading(song, compact: false, roomy: roomy).frame(width: width, height: height)
                .opacity(isOpen ? 0 : 1).animation(fade(in: !isOpen, delay: 0.15), value: isOpen)
                .allowsHitTesting(!isOpen).accessibilityHidden(isOpen)
            heading(song, compact: true, roomy: roomy).frame(width: max(0, width - inset), height: height)
                .opacity(isOpen ? 1 : 0).animation(fade(in: isOpen, delay: 0.2), value: isOpen)
                .allowsHitTesting(isOpen).accessibilityHidden(!isOpen)
        }
        // Moves both as one, or the text would travel with the delay meant only for its fade.
        .geometryGroup()
        .offset(y: isOpen ? openAt : closedAt)
        .animation(move, value: isOpen)
    }

    /// The title and artist with the song's buttons beside them, as in Apple Music. It's `compact` beside the
    /// small artwork and `roomy` on larger screens.
    private func heading(_ song: Song, compact: Bool, roomy: Bool) -> some View {
        let title: Font =
            roomy
            ? (compact ? .title2.weight(.bold) : .largeTitle.weight(.bold))
            : compact ? .headline : .system(size: min(titleSize, 24), weight: .semibold)
        let artist: Font =
            roomy ? (compact ? .body : .title2) : compact ? .subheadline : .system(size: min(titleSize, 24))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: roomy ? 2 : 0) {
                // Each a layer of its own, which can move without the text being drawn again.
                Text(song.title).font(title).compositingGroup()
                    // Added to the colours behind it as in Apple Music, which makes it a touch heavier.
                    .blendMode(roomy ? .normal : .plusLighter)
                Button {
                    if let artist = store.artistPage(for: song) { store.pageRequest = .artist(artist) }
                } label: {
                    Text(song.artistName).font(artist).foregroundStyle(tint.opacity(0.64)).compositingGroup()
                }.accessibilityHint("Open artist page")
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: roomy ? 12 : 4) {
                if !compact || !roomy {
                    FavoriteToggle(id: song.id, kind: .song) { symbol in
                        Image(systemName: symbol).font(roomy ? .body : .system(size: 21.5, weight: .semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    // Otherwise a song change would look and feel like a tap on the star.
                    .id(song.id)
                    .background(.white.opacity(roomy ? 0.12 : 0), in: .circle)
                }
                menu(for: song).font(roomy ? .body : .system(size: 21.5, weight: .semibold))
                    .background(.white.opacity(roomy ? 0.12 : 0), in: .circle)
            }
            // The dots line up with the end of the progress bar, not the edge of their button.
            .padding(.trailing, roomy ? 0 : -6)
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// The controls on the larger screens.
    private var largeControls: some View {
        VStack(spacing: 24) {
            playback
            HStack(spacing: 12) {
                panelButton("Lyrics", symbol: "quote.bubble", value: .lyrics)
                panelButton("Queue", symbol: "list.bullet", value: .queue)
            }
        }.buttonStyle(.plain).foregroundStyle(.white)
    }

    private var transportControls: some View {
        HStack(spacing: 0) {
            transportButton("Previous song", action: { player.previous() }) {
                Image(systemName: "backward.fill").font(.system(size: 29.5))
            }
            transportButton(
                interface.isPlaying || interface.buffering ? "Pause" : "Play", bounces: false,
                action: { player.toggle() }
            ) {
                PlayPauseSymbol(isPlaying: interface.isPlaying || interface.buffering, loading: interface.buffering)
            }
            transportButton("Next song", action: { player.next() }) {
                Image(systemName: "forward.fill").font(.system(size: 29.5))
            }
        }.foregroundStyle(.white).frame(maxWidth: .infinity)
    }

    private func transportButton(
        _ label: String, bounces: Bool = true, action: @escaping () -> Void, @ViewBuilder icon: () -> some View
    ) -> some View {
        Button(action: action) { icon().frame(width: 105.5, height: 72).contentShape(Rectangle()) }
            .buttonStyle(TransportButtonStyle(bounces: bounces)).accessibilityLabel(label)
    }

    /// Lyrics, AirPlay and the queue, as in Apple Music.
    private var bottomControls: some View {
        HStack(spacing: 70) {
            panelIconButton("Lyrics", hint: "lyrics", value: .lyrics) {
                Image(systemName: "quote.bubble").font(.system(size: 20, weight: .medium))
            }
            AirPlayButton { player.claimNowPlaying() }
            panelIconButton("Queue", hint: "play queue", value: .queue) {
                Image(systemName: "list.bullet").font(.system(size: 20.5, weight: .medium))
            }
            .overlay { if panel != .queue { modeBadge.offset(x: 20, y: -18).allowsHitTesting(false) } }
        }.buttonStyle(.plain)
    }

    /// Shows on the queue button that songs repeat or play in a random order.
    @ViewBuilder private var modeBadge: some View {
        let queue = interface.queue
        let symbol: String? =
            switch queue.repeatMode {
            case .one: "repeat.1"
            case .all: "repeat"
            case .off: queue.shuffled ? "shuffle" : nil
            }
        if let symbol {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(lowerTint.opacity(0.13), in: .circle)
                .accessibilityHidden(true)
        }
    }

    /// Opens or closes a panel on iPhone. While it's open, the icon is cut out of a filled circle.
    private func panelIconButton(
        _ title: String, hint: String, value: PlayerPanel, @ViewBuilder icon: () -> some View
    ) -> some View {
        let selected = panel == value
        return Button {
            toggle(value)
        } label: {
            ZStack {
                icon().opacity(selected ? 0 : 1)
                Circle().overlay { icon().foregroundStyle(.black).blendMode(.destinationOut) }
                    .compositingGroup().frame(width: 38, height: 38).opacity(selected ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: selected)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .foregroundStyle(lowerTint.opacity(0.64))
        .buttonStyle(PlayerButtonStyle(onPress: prepare))
        .accessibilityLabel(title).accessibilityHint(selected ? "Close \(hint)" : "Open \(hint)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The seek bar and playback buttons on the larger screens.
    private var playback: some View {
        VStack(spacing: 20) {
            PlayerSeekView(roomy: true)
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

    /// The small artwork, which closes the panel. The lyrics cover the button that opened them.
    private func closeButton(side: CGFloat) -> some View {
        Color.clear.frame(width: side, height: side).contentShape(Rectangle())
            .onTapGesture { if let panel { toggle(panel) } }
            .allowsHitTesting(isOpen)
            .accessibilityElement().accessibilityHidden(!isOpen).accessibilityAddTraits(.isButton)
            .accessibilityLabel(shownPanel == .lyrics ? "Close lyrics" : "Close play queue")
    }

    private func closeHandle(_ color: Color, width: CGFloat, height: CGFloat) -> some View {
        Button {
            close()
        } label: {
            PlayerHandle(color: color.opacity(0.4)).frame(width: width, height: height)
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

    /// Opens or closes a panel on the larger screens.
    private func panelButton(_ title: String, symbol: String, value: PlayerPanel) -> some View {
        let selected = panel == value
        return Button {
            toggle(value)
        } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.white.opacity(selected ? 1 : 0.12), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(PlayerButtonStyle(onPress: prepare))
        .accessibilityAddTraits(selected ? .isSelected : []).hoverEffect()
    }

    @ViewBuilder private var playbackError: some View {
        if let error = interface.error {
            VStack(spacing: 6) {
                Text(error).font(.footnote).foregroundStyle(.white).multilineTextAlignment(.center)
                Button("Retry playback", systemImage: "arrow.clockwise") { player.retry() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func menu(for song: Song) -> some View {
        Menu {
            SongMenuItems(song: song, inPlayer: true)
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(song.title)")
    }

    private func close() { onClose(0) }
}

extension GeometryProxy {
    /// Where the screen folds, reported only while an iPhone Duo is partly folded.
    var fold: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).first?.frame
    }

    /// Whether the player uses its iPad layouts.
    var isSpaciousForPlayer: Bool { fold == nil && size.width >= 600 && size.height >= 600 }
}

/// Lifts a panel into place as it opens and lets it drop away as it closes.
private struct PanelMotion: ViewModifier {
    let isOpen: Bool
    let primed: Bool
    let travel: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(isOpen || reduceMotion ? 1 : 0.91, anchor: .top)
            .offset(y: isOpen || reduceMotion ? 0 : travel)
            .animation(reduceMotion ? nil : NowPlayingView.spring, value: isOpen)
            .opacity(isOpen ? 1 : primed ? 0.005 : 0)
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.2)
                    : isOpen ? .easeOut(duration: 0.18).delay(0.13) : .easeOut(duration: 0.13).delay(0.03),
                value: isOpen)
    }
}

/// Shows one of the two panels, crossfading only when one replaces the other.
private struct PanelVisibility: ViewModifier {
    let shown: Bool
    let active: Bool
    /// Draws the panel ahead of time. Panels are too faint to see while they're closed.
    let rehearses: Bool
    let animates: Bool

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : rehearses ? 0.5 : 0).animation(
                animates ? .easeInOut(duration: 0.2) : nil, value: shown
            )
            .allowsHitTesting(active).accessibilityHidden(!active)
    }
}

/// Fades a panel out just above the controls.
private struct PanelFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: NowPlayingView.panelFade)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 72)
        }
    }
}
