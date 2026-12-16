import AVFoundation
import MediaPlayer
import SwiftUI
import HarmonyCore

/// Library, queue and accessory views observe controls without observing the playback clock.
@MainActor
final class PlaybackInterfaceState: ObservableObject {
    @Published fileprivate(set) var queue = PlaybackQueue()
    var current: Song? { queue.current }
    @Published fileprivate(set) var expanded = false
    @Published fileprivate(set) var isPlaying = false
    @Published fileprivate(set) var buffering = false
    @Published fileprivate(set) var error: String?
    /// The playing audio's levels, which drive the visualizer beside the playing song.
    let levels = AudioLevelMeter()
}

@MainActor
final class PlayerStore: ObservableObject {
    let interface = PlaybackInterfaceState()
    @Published private(set) var queue = PlaybackQueue() {
        didSet {
            interface.queue = queue
            // Shuffle, repeat and edits to Up Next can change which song comes next.
            refreshPreload()
        }
    }
    @Published private(set) var isPlaying = false {
        didSet { if interface.isPlaying != isPlaying { interface.isPlaying = isPlaying } }
    }
    @Published private(set) var buffering = false {
        didSet { if interface.buffering != buffering { interface.buffering = buffering } }
    }
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var canSeek = false
    @Published private(set) var playbackID = UUID()
    @Published var error: String? {
        didSet { if interface.error != error { interface.error = error } }
    }
    @Published var expanded = false {
        didSet {
            if interface.expanded != expanded { interface.expanded = expanded }
        }
    }
    /// Plays the current song and, with gapless playback on, runs straight into the next one.
    private var player: GaplessAudioPlayer!
    /// The song the player has loaded, so a stale load isn't mistaken for the current one.
    private var loadedSongID: String?
    static let gaplessKey = "gaplessPlayback"
    private var gaplessEnabled: Bool { UserDefaults.standard.object(forKey: Self.gaplessKey) as? Bool ?? true }
    static let crossfadeKey = "crossfadeEnabled"
    static let crossfadeSecondsKey = "crossfadeSeconds"
    static let crossfadeRange: ClosedRange<Double> = 1...12

    /// How long `next` should fade in over `song`, or zero for none. The next track of the same
    /// album was made to follow on directly, so it plays gapless instead.
    private func crossfade(from song: Song, to next: Song) -> Double {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.crossfadeKey), !next.continuesAlbum(from: song) else { return 0 }
        let seconds = defaults.object(forKey: Self.crossfadeSecondsKey) as? Double ?? 6
        return min(max(seconds, Self.crossfadeRange.lowerBound), Self.crossfadeRange.upperBound)
    }
    private var library: LocalMusicLibrary?
    private var clock: Timer?
    private var notifications: [NSObjectProtocol] = []
    private var remoteCommands: RemotePlaybackCommands?
    private var artworkTask: Task<Void, Never>?
    private let artwork: ArtworkCache
    private var mediaArtwork: MPMediaItemArtwork?
    private var artworkRevision: UUID?
    private var publication = NowPlayingPublication()
    private var timeline = PlaybackTimeline()
    private var resumeAfterInterruption = false
    private var wantsPlayback = false
    private var atEnd = false
    var current: Song? { queue.current }

    init(artwork: ArtworkCache) {
        self.artwork = artwork
        player = GaplessAudioPlayer(meter: interface.levels) { [weak self] event in self?.handle(event) }
        configurePlayerObservation()
        configureAudioObservation()
        remoteCommands = RemotePlaybackCommands(player: self)
    }

    private func configurePlayerObservation() {
        let clock = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes keep the time moving while a list scrolls.
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        notifications.append(
            NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
            ) { [weak self] _ in
                // A new route or hardware format stops the engine; carry on from the same place.
                Task { @MainActor in
                    guard let self, self.loadedSongID != nil else { return }
                    do { try self.player.recover() } catch { self.fail("Audio playback stopped. Try again.") }
                    self.syncPlaying()
                }
            })
    }

    private func handle(_ event: GaplessAudioPlayer.Event) {
        switch event {
        case .advanced(let id): advanced(to: id)
        case .ended: didReachEnd()
        }
    }

    /// Mirrors the player's state into `isPlaying` and the lock screen.
    private func syncPlaying() {
        let playing = player.isPlaying
        if isPlaying != playing { isPlaying = playing }
        tick()
        updateNowPlaying()
    }

    private func configureAudioObservation() {
        notifications.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main
            ) { [weak self] event in
                guard
                    let context = event.userInfo?[AVAudioSession.deactivationContextKey]
                        as? AVAudioSession.DeactivationContext,
                    context.source == .system
                else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.resumeAfterInterruption = self.resumeAfterInterruption || self.wantsPlayback
                    self.wantsPlayback = false
                    self.player.pause()
                    self.syncPlaying()
                }
            })
        notifications.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main
            ) { [weak self] event in
                guard
                    let context = event.userInfo?[AVAudioSession.resumptionContextKey]
                        as? AVAudioSession.ResumptionContext
                else { return }
                let shouldResume = context.recommendation == .shouldResume
                Task { @MainActor in
                    guard let self, self.resumeAfterInterruption else { return }
                    self.resumeAfterInterruption = false
                    if shouldResume { self.resume() } else { self.wantsPlayback = false }
                }
            })
        notifications.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { [weak self] event in
                let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    Task { @MainActor in self?.pause() }
                }
            })
    }

    func configure(library: LocalMusicLibrary?) { self.library = library }
    func refreshMetadata(_ songs: [Song]) {
        let oldArtwork = current?.coverArt
        queue.refreshMetadata(songs)
        if current?.coverArt != oldArtwork, let id = current?.coverArt, let library {
            artworkTask?.cancel()
            loadArtwork(id: id, library: library, playbackID: playbackID)
        }
        updateNowPlaying(force: true)
    }
    func play(_ songs: [Song], at index: Int = 0, shuffle: Bool = false) {
        guard !songs.isEmpty else { return }
        queue.replace(songs, startingAt: index, shuffle: shuffle)
        loadCurrent()
    }

    /// Plays the songs in random order, starting from a random one.
    func shuffle(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        play(songs, at: Int.random(in: songs.indices), shuffle: true)
    }

    /// Queues the songs right after the current one, in order. With nothing playing they play now.
    func playNext(_ songs: [Song]) {
        guard current != nil else { return play(songs) }
        queue.append(songs, next: true)
    }

    /// Queues the songs at the end. With nothing playing they play now.
    func addToQueue(_ songs: [Song]) {
        guard current != nil else { return play(songs) }
        queue.append(songs, next: false)
    }

    /// Removes a song from Up Next; `index` is its position in the queue.
    func removeFromUpNext(at index: Int) { queue.removeUpcoming(at: [index]) }
    func clearUpNext() { queue.clearUpcoming() }
    func toggleShuffle() { queue.toggleShuffle() }

    func select(_ index: Int) {
        guard queue.songs.indices.contains(index) else { return }
        queue.select(index)
        loadCurrent()
    }

    func toggle() { wantsPlayback ? pause() : resume() }
    func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        player.pause()
        syncPlaying()
    }
    func resume() {
        guard current != nil else { return }
        if error != nil || loadedSongID != current?.id {
            loadCurrent()
            return
        }
        do {
            try activateAudio()
            resumeAfterInterruption = false
            if atEnd { seek(0) }
            wantsPlayback = true
            try player.play()
            syncPlaying()
        } catch { fail("Audio playback could not start. Try again.") }
    }

    func retry() { loadCurrent() }
    func seek(_ seconds: Double) {
        guard canSeek, loadedSongID != nil else { return }
        guard let request = timeline.beginSeek(to: seconds) else { return }
        atEnd = false
        player.seek(to: request.target)
        // A seek into a finished song plays on if playback was wanted.
        if wantsPlayback && !player.isPlaying { try? player.play() }
        timeline.completeSeek(request, at: player.timing?.elapsed ?? request.target)
        publishTimeline()
        syncPlaying()
        updateNowPlaying(force: true)
    }

    func previous() {
        if elapsed <= 3, queue.previous() {
            loadCurrent()
        } else {
            seek(0)
        }
    }

    func next(automatic: Bool = false) {
        if queue.advance(automatic: automatic) {
            loadCurrent()
        } else if automatic {
            pause()
            atEnd = true
            tick()
        }
    }

    /// Takes removed songs out of the queue without interrupting playback. A removed current song
    /// gives way to the next one in the same play/pause state; a replaced copy resumes where it was.
    func removeFromQueue(_ ids: Set<String>, replacements: [String: Song] = [:]) {
        guard current != nil else { return }
        let playing = wantsPlayback
        let position = elapsed
        switch queue.remove(ids, replacements: replacements) {
        case .unchanged: break
        case .replaced: loadCurrent(autoplay: playing, at: position)
        case .advanced: loadCurrent(autoplay: playing)
        case .ended: stop()
        }
    }

    func cycleRepeat() {
        switch queue.repeatMode {
        case .off: queue.repeatMode = .all
        case .all: queue.repeatMode = .one
        case .one: queue.repeatMode = .off
        }
    }

    func stop() {
        playbackID = UUID()
        timeline.reset(duration: 0)
        wantsPlayback = false
        resumeAfterInterruption = false
        atEnd = false
        canSeek = false
        player.stop()
        loadedSongID = nil
        cancelItemWork()
        mediaArtwork = nil
        artworkRevision = nil
        publication.reset()
        queue = PlaybackQueue()
        elapsed = 0
        duration = 0
        isPlaying = false
        buffering = false
        error = nil
        expanded = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func cancelItemWork() {
        artworkTask?.cancel()
        artworkTask = nil
    }

    private func activateAudio() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try session.setActive(true)
    }

    private func loadCurrent(autoplay: Bool = true, at start: Double = 0) {
        guard let song = current, let library else { return }
        let playbackID = UUID()
        self.playbackID = playbackID
        timeline.reset(duration: Double(song.duration ?? 0))
        publishTimeline()
        error = nil
        canSeek = false
        resumeAfterInterruption = false
        wantsPlayback = false
        atEnd = false
        mediaArtwork = nil
        artworkRevision = nil
        cancelItemWork()
        player.stop()
        loadedSongID = nil
        do {
            // Leave other apps' audio alone when the song starts paused.
            if autoplay { try activateAudio() }
            let url = try library.fileURL(song.id)
            do { try player.load(id: song.id, url: url, at: start) } catch {
                return fail("This audio format could not be played. Import a supported file and try again.")
            }
            loadedSongID = song.id
            canSeek = true
            refreshTiming()
            wantsPlayback = autoplay
            if autoplay { try player.play() }
            syncPlaying()
            interface.levels.reset()
            refreshPreload()
            if let id = song.coverArt {
                loadArtwork(id: id, library: library, playbackID: playbackID)
            }
        } catch LocalLibraryError.folderUnavailable where !library.foldersOpened {
            // Linked folders open in the background at launch; try once more when they're ready.
            // They're open by then, so a second failure reports normally instead of retrying.
            Task {
                await library.openLinkedFolders()
                guard self.playbackID == playbackID else { return }
                loadCurrent(autoplay: autoplay, at: start)
            }
        } catch let error as LocalLibraryError {
            // Linked-folder problems say what to do (reconnect the folder, or wait for iCloud).
            fail(error.localizedDescription)
        } catch { fail("Playback could not start. Check that the imported file is still available.") }
    }

    /// Queues the song that would play next to follow the current one without a gap, or takes
    /// it out when that changes. Without one the player stops at the end and `didReachEnd`
    /// starts the next song itself.
    func refreshPreload() {
        guard let loadedSongID, let song = current, loadedSongID == song.id else { return }
        var lookahead = queue
        let following = error == nil && lookahead.advance(automatic: true) ? lookahead.current : nil
        let fade = following.map { crossfade(from: song, to: $0) } ?? 0
        // Without gapless or a crossfade, the player stops at the end and the next song starts
        // normally.
        let next = fade > 0 || gaplessEnabled ? following : nil
        let url = next.flatMap { try? library?.fileURL($0.id) }
        player.setNext(id: url == nil ? nil : next?.id, url: url, crossfade: fade)
    }

    /// The player ran straight into the queued song: the queue moves on to match, without
    /// touching the audio.
    private func advanced(to id: String) {
        var lookahead = queue
        guard lookahead.advance(automatic: true), lookahead.current?.id == id else {
            // The queue changed under the player; start the song it expects instead.
            return next(automatic: true)
        }
        playbackID = UUID()
        loadedSongID = id
        // Queues the song after this one.
        queue = lookahead
        timeline.reset(duration: Double(current?.duration ?? 0))
        atEnd = false
        mediaArtwork = nil
        artworkRevision = nil
        cancelItemWork()
        refreshTiming()
        syncPlaying()
        updateNowPlaying(force: true)
        if let id = current?.coverArt, let library {
            loadArtwork(id: id, library: library, playbackID: playbackID)
        }
    }

    private func loadArtwork(id: String, library: LocalMusicLibrary, playbackID: UUID) {
        let artwork = artwork
        artworkTask = Task { [weak self] in
            guard let image = await artwork.image(id: id, library: library, size: 600), !Task.isCancelled,
                let self, self.playbackID == playbackID
            else { return }
            self.mediaArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artworkRevision = UUID()
            self.updateNowPlaying()
        }
    }

    private func tick() {
        guard current != nil, let timing = player.timing else { return }
        refreshTiming(duration: timing.duration)
        guard timeline.tick(at: timing.elapsed) else { return }
        publishTimeline()
    }

    private func refreshTiming(duration: Double? = nil) {
        let oldDuration = timeline.duration
        if let seconds = duration ?? player.timing?.duration { timeline.updatePreciseDuration(seconds) }
        let available = loadedSongID != nil && timeline.duration > 0 && error == nil
        if canSeek != available { canSeek = available }
        publishTimeline()
        if timeline.duration != oldDuration { updateNowPlaying() }
    }

    private func publishTimeline() {
        if elapsed != timeline.elapsed { elapsed = timeline.elapsed }
        if duration != timeline.duration { duration = timeline.duration }
    }

    private func fail(_ message: String) {
        wantsPlayback = false
        resumeAfterInterruption = false
        if let request = timeline.pendingSeek {
            timeline.completeSeek(request, at: player.timing?.elapsed ?? 0)
            publishTimeline()
        }
        player.pause()
        canSeek = false
        error = message
        syncPlaying()
    }

    private func didReachEnd() {
        if wantsPlayback {
            next(automatic: true)
        } else {
            atEnd = true
            syncPlaying()
        }
    }

    private func updateNowPlaying(force: Bool = false) {
        guard let song = current else { return }
        let rate: Float =
            timeline.pendingSeek == nil && error == nil && wantsPlayback && isPlaying ? 1 : 0
        let state = NowPlayingPublication.State(
            playbackID: playbackID, duration: duration, rate: rate,
            artworkRevision: artworkRevision, seekID: timeline.pendingSeek?.id,
            failed: error != nil)
        guard publication.shouldPublish(state, force: force) else { return }
        // Capture the precise reference time on transport changes rather than the last UI tick.
        let actualTime = player.timing?.elapsed ?? .nan
        let position = timeline.pendingSeek == nil && actualTime.isFinite ? max(0, actualTime) : elapsed
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artistName,
            MPMediaItemPropertyAlbumTitle: song.album ?? "", MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: duration > 0 ? min(duration, position) : position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let mediaArtwork { info[MPMediaItemPropertyArtwork] = mediaArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    deinit {
        clock?.invalidate()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        artworkTask?.cancel()
    }
}
