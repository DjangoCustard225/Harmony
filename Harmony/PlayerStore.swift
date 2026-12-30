import AVFoundation
import MediaPlayer
import SwiftUI
import HarmonyCore

/// Library, queue and accessory views observe controls without observing the playback clock.
/// Views only redraw for the properties they read: song rows read `currentID`, so play, pause and
/// buffering changes redraw the playing row alone.
@MainActor
@Observable
final class PlaybackInterfaceState {
    /// The whole queue, for the page that lists it. Any edit changes it, so other views read the parts below,
    /// which only change when they're different.
    private(set) var queue = PlaybackQueue()
    private(set) var current: Song?
    /// The playing song's ID, changed only when a different song starts.
    private(set) var currentID: String?
    /// Changed only when the first song starts or the last one goes.
    private(set) var hasSong = false
    private(set) var shuffled = false
    private(set) var repeatMode = RepeatMode.off
    /// The cover of the song after the playing one.
    private(set) var nextCover: String?
    fileprivate(set) var expanded = false
    fileprivate(set) var isPlaying = false
    fileprivate(set) var buffering = false
    fileprivate(set) var error: String?
    /// Changes each time a song starts, even the same one again.
    fileprivate(set) var playbackID = UUID()
    fileprivate(set) var duration: Double = 0
    fileprivate(set) var canSeek = false
    /// The time played in whole seconds. What moves more smoothly follows `PlayerStore.elapsed` by itself.
    fileprivate(set) var seconds = 0
    /// The playing audio's levels, which drive the visualizer beside the playing song.
    let levels = AudioLevelMeter()

    fileprivate func update(queue: PlaybackQueue) {
        self.queue = queue
        let current = queue.current, nextCover = queue.upcoming.first?.coverArt
        if self.current != current { self.current = current }
        if currentID != current?.id { currentID = current?.id }
        if hasSong != (current != nil) { hasSong.toggle() }
        if shuffled != queue.shuffled { shuffled = queue.shuffled }
        if repeatMode != queue.repeatMode { repeatMode = queue.repeatMode }
        if self.nextCover != nextCover { self.nextCover = nextCover }
    }
}

/// Changes to the app's audio session. They ask the system's audio service and can take longer than a
/// frame, so they run in order on their own queue.
private enum AudioSession {
    private static let queue = DispatchQueue(label: "app.harmony.music.session", qos: .userInitiated)

    private static func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try session.setActive(true)
    }

    /// Returns once other apps' audio has stopped.
    static func activateNow() throws { try queue.sync { try start() } }

    /// The same without holding up the main thread.
    static func activate() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result { try start() }) }
        }
    }

    static func deactivate() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

@MainActor
final class PlayerStore {
    let interface = PlaybackInterfaceState()
    @Published private(set) var queue = PlaybackQueue() {
        didSet {
            interface.update(queue: queue)
            // Shuffle, repeat and edits to Up Next can change which song comes next.
            refreshPreload()
            scheduleQueueSave()
        }
    }
    @Published private(set) var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            interface.isPlaying = isPlaying
            runClock()
        }
    }
    private(set) var buffering = false {
        didSet { if interface.buffering != buffering { interface.buffering = buffering } }
    }
    /// The time played as the open player shows it. It's up to a second old while that's closed, unlike `position`.
    @Published private(set) var elapsed: Double = 0 {
        didSet {
            let seconds = elapsed.isFinite ? Int(elapsed) : 0
            if interface.seconds != seconds { interface.seconds = seconds }
        }
    }
    private(set) var duration: Double = 0 {
        didSet { if interface.duration != duration { interface.duration = duration } }
    }
    private(set) var canSeek = false {
        didSet { if interface.canSeek != canSeek { interface.canSeek = canSeek } }
    }
    private(set) var playbackID = UUID() { didSet { interface.playbackID = playbackID } }
    @Published var error: String? {
        didSet { if interface.error != error { interface.error = error } }
    }
    @Published var expanded = false {
        didSet {
            guard expanded != oldValue else { return }
            interface.expanded = expanded
            // It opens with the right time, which then moves smoothly.
            if expanded { tick() }
            runClock()
        }
    }
    /// Plays the current song and, with crossfade on, blends it into the next one.
    private var player: CrossfadePlayer!
    /// The song the player has loaded, so a stale load isn't mistaken for the current one.
    private var loadedSongID: String?
    static let crossfadeKey = "crossfadeEnabled"
    static let crossfadeSecondsKey = "crossfadeSeconds"
    static let crossfadeRange: ClosedRange<Double> = 1...12
    static let defaultCrossfadeSeconds = 4.0

    /// How long `next` should fade in over `song`, or zero for none. A song repeating itself
    /// starts over instead of fading into itself.
    private func crossfade(from song: Song, to next: Song) -> Double {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.crossfadeKey), next.id != song.id else { return 0 }
        let seconds = defaults.object(forKey: Self.crossfadeSecondsKey) as? Double ?? Self.defaultCrossfadeSeconds
        return min(max(seconds, Self.crossfadeRange.lowerBound), Self.crossfadeRange.upperBound)
    }
    static let replayGainKey = "replayGain"
    /// ReplayGain tags read from songs' files, for songs whose saved tags have none.
    private var replayGains: [String: ReplayGain] = [:]
    /// Measures the songs that have no tags at all.
    let loudness = LoudnessStore()
    let equalizer = EqualizerStore()

    private var replayGainMode: ReplayGainMode {
        UserDefaults.standard.string(forKey: Self.replayGainKey).flatMap(ReplayGainMode.init) ?? .off
    }

    /// The song's volume, or nil when its file has to be read or measured first.
    private func knownGain(of id: String) -> Float? {
        let mode = replayGainMode
        guard mode != .off else { return 1 }
        guard let library, let track = library.track(id) else { return nil }
        if let saved = track.metadata.map(ReplayGain.init), !saved.isEmpty { return saved.scale(for: mode) }
        guard let tags = replayGains[id] else { return nil }
        guard tags.isEmpty else { return tags.scale(for: mode) }
        // Songs without an album only share its placeholder name.
        let album =
            mode == .album && !track.fields.album.isEmpty
            ? library.index.tracks.filter { $0.song.albumId == track.song.albumId } : []
        return loudness.gain(of: track, album: album)?.scale(for: mode)
    }

    private func gain(of id: String, url: URL) async -> Float {
        if let known = knownGain(of: id) { return known }
        if replayGains[id] == nil { replayGains[id] = await LocalMetadataReader.replayGain(url) }
        if let known = knownGain(of: id) { return known }
        if let track = library?.track(id) { await loudness.measure(track, url: url) }
        return knownGain(of: id) ?? 1
    }

    /// Applies a changed ReplayGain setting to the playing song and the one queued after it.
    func refreshReplayGain() {
        guard let library, let loadedSongID else { return }
        var lookahead = queue
        let next = lookahead.advance(automatic: true) ? lookahead.current?.id : nil
        for id in Set([loadedSongID, next].compactMap { $0 }) {
            Task {
                guard let url = await library.localURL(id) else { return }
                player.setGain(await gain(of: id, url: url), for: id)
            }
        }
    }

    /// Measures the library's songs in the background while ReplayGain is on.
    func measureLoudness() {
        guard let library, replayGainMode != .off else { return loudness.stop() }
        loudness.measureAll(in: library, first: current?.albumId) { [weak self] in self?.refreshReplayGain() }
    }
    private var library: LocalMusicLibrary?
    private var clock: Timer?
    private lazy var inBackground = UIApplication.shared.applicationState == .background
    private var notifications: [NSObjectProtocol] = []
    private var remoteCommands: RemotePlaybackCommands?
    private var artworkTask: Task<Void, Never>?
    private let artwork: ArtworkCache
    private let motionArtwork: MotionArtworkStore
    private var mediaArtwork: MPMediaItemArtwork?
    private var silence: AVAudioPlayer?
    private var artworkRevision: UUID?
    private var publication = NowPlayingPublication()
    private var timeline = PlaybackTimeline()
    private var resumeAfterInterruption = false
    private var wantsPlayback = false
    private var atEnd = false
    /// Opening the current song, which may first wait for it to download.
    private var loading: Task<Void, Never>?
    /// Waiting for the next song to download, to queue it for its crossfade.
    private var prefetching: Task<Void, Never>?
    private var savingQueue: Task<Void, Never>?
    private var savedPosition: Double = 0
    /// Play was pressed before the saved queue was back, as a car does when it connects.
    private var resumeWhenRestored = false
    var current: Song? { queue.current }
    /// The time played right now.
    var position: Double {
        guard timeline.pendingSeek == nil, let time = player.timing?.elapsed, time.isFinite else { return elapsed }
        return duration > 0 ? min(duration, max(0, time)) : max(0, time)
    }

    init(artwork: ArtworkCache, motionArtwork: MotionArtworkStore) {
        self.artwork = artwork
        self.motionArtwork = motionArtwork
        interface.playbackID = playbackID
        player = CrossfadePlayer(meter: interface.levels, equalizer: equalizer.unit) { [weak self] event in
            self?.handle(event)
        }
        configurePlayerObservation()
        configureAudioObservation()
        remoteCommands = RemotePlaybackCommands(player: self)
        motionArtwork.onChange = { [weak self] in
            // A song that's still loading is published once it's ready.
            guard let self, loadedSongID != nil else { return }
            updateNowPlaying(force: true)
        }
    }

    /// Moves the time along while a song plays. Only the open player shows it; the rest of the time it just
    /// keeps the saved position fresh.
    private func runClock() {
        clock?.invalidate()
        clock = nil
        guard isPlaying else { return }
        let interval = expanded && !inBackground ? 0.1 : 1
        let clock = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        clock.tolerance = interval / 10
        // Common modes keep the time moving while a list scrolls.
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    private func configurePlayerObservation() {
        for (name, background) in [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.willEnterForegroundNotification, false),
        ] {
            notifications.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.inBackground = background
                        // The first frame back already shows the right time.
                        self.tick()
                        self.runClock()
                    }
                })
        }
        notifications.append(
            NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
            ) { [weak self] _ in
                // A new route or hardware format stops the engine; carry on from the same place.
                Task { @MainActor in
                    guard let self, self.loadedSongID != nil else { return }
                    let playbackID = self.playbackID
                    do { try await self.player.recover() } catch {
                        guard self.playbackID == playbackID else { return }
                        self.fail("Audio playback stopped. Try again.")
                    }
                    self.syncPlaying()
                }
            })
    }

    private func handle(_ event: CrossfadePlayer.Event) {
        // The song it's about has just given way to one the user picked, which is still opening.
        guard loadedSongID != nil else { return }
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
                forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
            ) { [weak self] _ in
                // The reset leaves the audio engine unusable; build a new one and carry on.
                Task { @MainActor in
                    guard let self else { return }
                    let playbackID = self.playbackID
                    do {
                        if self.wantsPlayback { try await AudioSession.activate() }
                        try await self.player.rebuild()
                    } catch {
                        guard self.playbackID == playbackID else { return }
                        self.fail("Audio playback stopped. Try again.")
                    }
                    self.syncPlaying()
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

    // MARK: Saved session

    private static let positionKey = "playbackPosition"
    private static let positionSongKey = "playbackPositionSong"

    /// The queue saved when Harmony last closed. `song` finds a song in the library by ID.
    nonisolated static func savedQueue(song: (String) -> Song?) -> PlaybackQueue? {
        let saved: PlaybackQueue.Saved? = try? LibraryLocations.read(LibraryLocations.queue)
        return saved.flatMap { PlaybackQueue($0, song: song) }
    }

    /// Brings back the last queue, paused where it was.
    func restoreSession(_ restored: PlaybackQueue?) {
        defer {
            if resumeWhenRestored { resume() }
            resumeWhenRestored = false
        }
        guard current == nil, let restored else { return }
        let defaults = UserDefaults.standard
        let position =
            defaults.string(forKey: Self.positionSongKey) == restored.current?.id
            ? defaults.double(forKey: Self.positionKey) : 0
        queue = restored
        loadCurrent(autoplay: false, at: position)
    }

    /// Remembers where in the current song playback is, so it comes back after iOS closes the app.
    func saveSession(position: Double? = nil) {
        // At launch, before the last queue is back, there's nothing newer to remember.
        guard current != nil else { return }
        // A song that has finished starts over next time.
        let position = position ?? (atEnd ? 0 : self.position)
        savedPosition = position
        UserDefaults.standard.set(position, forKey: Self.positionKey)
        UserDefaults.standard.set(current?.id, forKey: Self.positionSongKey)
    }

    /// Writes the queue soon after it changes; a burst of changes is written once.
    private func scheduleQueueSave() {
        savingQueue?.cancel()
        savingQueue = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            writeQueue()
        }
    }

    /// Writes the queue now, for example as the app leaves the foreground, when a pending write
    /// might not get to run. `waitForWrites` returns once it's done.
    func flushSession() {
        saveSession()
        guard let savingQueue else { return }
        savingQueue.cancel()
        writeQueue()
    }

    func waitForWrites() async {
        await withCheckedContinuation { continuation in Self.queueWrites.async { continuation.resume() } }
    }

    /// Queue writes, one after another. A long queue takes a while to encode, so it isn't done on the
    /// main thread.
    private static let queueWrites = DispatchQueue(label: "app.harmony.music.queue", qos: .utility)

    private func writeQueue() {
        savingQueue = nil
        let queue = queue
        Self.queueWrites.async {
            if queue.songs.isEmpty {
                try? FileManager.default.removeItem(at: LibraryLocations.queue)
            } else if let data = try? JSONEncoder().encode(queue.saved) {
                try? data.write(to: LibraryLocations.queue, options: .atomic)
            }
        }
    }

    /// Takes over songs' new tags. With `newCovers`, a song can also have another picture under the same ID.
    func refreshMetadata(_ songs: [Song], newCovers: Bool = false) {
        let oldArtwork = current?.coverArt
        queue.refreshMetadata(songs)
        if newCovers || current?.coverArt != oldArtwork {
            artworkTask?.cancel()
            if let id = current?.coverArt, let library {
                loadArtwork(id: id, library: library, playbackID: playbackID)
            } else {
                mediaArtwork = nil
                artworkRevision = nil
            }
        }
        updateNowPlaying(force: true)
    }
    /// Whether a song can be played or queued now; linked iCloud songs can't until they're
    /// downloaded. Set by the app.
    var isPlayable: (String) -> Bool = { _ in true }
    /// Called when the song, its position or playing changes, for the widgets.
    var onNowPlayingChange: () -> Void = {}
    /// Called when someone picks something to play, for Siri to learn what they like.
    var onPlay: ([Song], Song) -> Void = { _, _ in }
    /// Whether playback was asked for and hasn't started yet.
    var isOpening: Bool { wantsPlayback && !isPlaying && error == nil }

    /// Plays the songs from `index`, leaving out ones that can't play yet.
    func play(_ songs: [Song], at index: Int = 0, shuffle: Bool = false) {
        guard songs.indices.contains(index) else { return }
        let playable = songs.filter { isPlayable($0.id) }
        // Start from the chosen song, or the next one that can play.
        guard let start = songs[index...].firstIndex(where: { isPlayable($0.id) }) else { return }
        let position = songs[..<start].filter { isPlayable($0.id) }.count
        queue.replace(playable, startingAt: position, shuffle: shuffle)
        loadCurrent()
        if let current { onPlay(playable, current) }
    }

    /// Plays the songs in random order, starting from a random one.
    func shuffle(_ songs: [Song]) {
        let playable = songs.filter { isPlayable($0.id) }
        guard !playable.isEmpty else { return }
        play(playable, at: Int.random(in: playable.indices), shuffle: true)
    }

    /// Queues the songs right after the current one, in order. With nothing playing they play now.
    func playNext(_ songs: [Song]) {
        guard current != nil else { return play(songs) }
        queue.append(songs.filter { isPlayable($0.id) }, next: true)
    }

    /// Queues the songs at the end. With nothing playing they play now.
    func addToQueue(_ songs: [Song]) {
        guard current != nil else { return play(songs) }
        queue.append(songs.filter { isPlayable($0.id) }, next: false)
    }

    /// Removes a song from Up Next; `index` is its position in the queue.
    func removeFromUpNext(at index: Int) { queue.removeUpcoming(at: [index]) }
    func moveInUpNext(from source: Int, to destination: Int) { queue.moveUpcoming(from: source, to: destination) }
    func clearUpNext() { queue.clearUpcoming() }
    func toggleShuffle() { queue.toggleShuffle() }
    func setShuffled(_ shuffled: Bool) { if queue.shuffled != shuffled { queue.toggleShuffle() } }
    func setRepeat(_ mode: RepeatMode) { if queue.repeatMode != mode { queue.repeatMode = mode } }

    func select(_ index: Int) {
        guard queue.songs.indices.contains(index) else { return }
        queue.select(index)
        loadCurrent()
    }

    func toggle() { wantsPlayback ? pause() : resume() }
    func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        resumeWhenRestored = false
        buffering = false
        player.pause()
        syncPlaying()
        saveSession()
    }
    func resume() {
        guard current != nil else {
            if library == nil { resumeWhenRestored = true }
            return
        }
        if error == nil, loadedSongID == nil, loading != nil {
            // Still opening the song: it starts once it's ready.
            wantsPlayback = true
            buffering = true
            return
        }
        if error != nil || loadedSongID != current?.id {
            retry()
            return
        }
        resumeAfterInterruption = false
        if atEnd { seek(0) }
        wantsPlayback = true
        let playbackID = playbackID
        Task {
            do { try await startPlaying(playbackID) } catch {
                guard self.playbackID == playbackID, wantsPlayback else { return }
                // The speaker or headphones may have changed while Harmony was suspended. Opening the
                // song again sets the audio up from scratch, and reports the problem if that fails too.
                retry()
            }
        }
    }

    /// Starts the loaded song if it's still wanted by then. Waking the audio hardware and stopping
    /// other apps' audio can take longer than a frame, so neither happens on the main thread.
    private func startPlaying(_ playbackID: UUID, activating: Bool = true) async throws {
        if activating { try await AudioSession.activate() }
        guard self.playbackID == playbackID, wantsPlayback else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            player.play { continuation.resume(with: $0) }
        }
        guard self.playbackID == playbackID else { return }
        syncPlaying()
    }

    /// Makes the song that's paused show in the system's list of speakers. iOS names only the last app that
    /// played something, and a song from an earlier launch hasn't, so this plays a moment of silence. It
    /// leaves other apps' music alone.
    func claimNowPlaying() {
        guard current != nil, !wantsPlayback, !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        do {
            try AudioSession.activateNow()
            let silence = try silence ?? AVAudioPlayer(data: Self.silentClip)
            self.silence = silence
            silence.currentTime = 0
            silence.play()
            updateNowPlaying(force: true)
        } catch { /* The list of speakers still works without the song's name. */  }
    }

    /// Half a second of silence, as a WAV file.
    private static let silentClip: Data = {
        let rate: UInt32 = 8000, size = rate
        func bytes(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var clip = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        clip += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(rate) + bytes(rate * 2) + bytes(UInt16(2))
        clip += bytes(UInt16(16)) + Data("data".utf8) + bytes(size)
        return clip + Data(count: Int(size))
    }()

    /// Opens the current song again where it was.
    func retry() { loadCurrent(at: atEnd ? 0 : position) }
    func seek(_ seconds: Double) {
        guard canSeek, loadedSongID != nil else { return }
        guard let request = timeline.beginSeek(to: seconds) else { return }
        atEnd = false
        // The new place shows at once; the audio follows as soon as it's been read.
        publishTimeline()
        let playbackID = playbackID, wantedPlayback = wantsPlayback
        player.seek(to: request.target) { [weak self] in
            Task { @MainActor in
                guard let self, self.playbackID == playbackID, self.timeline.pendingSeek == request else { return }
                // A seek into a finished song plays on if playback was wanted.
                if wantedPlayback, self.wantsPlayback, !self.player.isPlaying {
                    await withCheckedContinuation { done in self.player.play { _ in done.resume() } }
                    guard self.playbackID == playbackID else { return }
                }
                self.timeline.completeSeek(request, at: self.player.timing?.elapsed ?? request.target)
                self.publishTimeline()
                self.syncPlaying()
                self.updateNowPlaying(force: true)
            }
        }
    }

    func previous() {
        if position <= 3, queue.previous() {
            loadCurrent()
        } else if loadedSongID == nil {
            loadCurrent(autoplay: wantsPlayback)
        } else {
            seek(0)
        }
    }

    func next(automatic: Bool = false) {
        if queue.advance(automatic: automatic) {
            // Skipping past a song that can't play beats stopping at it, above all in a car.
            loadCurrent(skipping: true)
        } else if automatic {
            pause()
            atEnd = true
            tick()
            saveSession()
        }
    }

    /// Takes removed songs out of the queue without interrupting playback. A removed current song
    /// gives way to the next one in the same play/pause state; a replaced copy resumes where it was.
    func removeFromQueue(_ ids: Set<String>, replacements: [String: Song] = [:]) {
        guard current != nil else { return }
        let playing = wantsPlayback
        let position = position
        switch queue.remove(ids, replacements: replacements) {
        case .unchanged: break
        case .replaced: loadCurrent(autoplay: playing, at: position)
        case .advanced: loadCurrent(autoplay: playing)
        case .ended: stop()
        }
    }

    func cycleRepeat() { queue.repeatMode = queue.repeatMode.next }

    func stop() {
        playbackID = UUID()
        timeline.reset(duration: 0)
        wantsPlayback = false
        resumeAfterInterruption = false
        atEnd = false
        canSeek = false
        player.stop()
        loadedSongID = nil
        loading?.cancel()
        loading = nil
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
        motionArtwork.follow(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        AudioSession.deactivate()
    }

    private func cancelItemWork() {
        artworkTask?.cancel()
        artworkTask = nil
        prefetching?.cancel()
        prefetching = nil
    }

    /// Loads the current song. When `skipping`, a song that can't be played gives way to the next
    /// one, so a long queue doesn't stop at one missing or undownloadable file; `attempts`
    /// counts the songs skipped so far.
    private func loadCurrent(autoplay: Bool = true, at start: Double = 0, skipping: Bool = false, attempts: Int = 0) {
        guard let song = current, let library else { return }
        let playbackID = UUID()
        self.playbackID = playbackID
        timeline.reset(duration: Double(song.duration ?? 0))
        // Shown, and saved if Harmony is left, before the song has opened.
        timeline.tick(at: start)
        publishTimeline()
        error = nil
        canSeek = false
        resumeAfterInterruption = false
        wantsPlayback = autoplay
        atEnd = false
        mediaArtwork = nil
        artworkRevision = nil
        cancelItemWork()
        player.unload()
        loadedSongID = nil
        loading?.cancel()
        motionArtwork.follow(song, next: queue.upcoming.first)
        saveSession(position: start)
        loading = Task {
            defer {
                if self.playbackID == playbackID {
                    loading = nil
                    buffering = false
                }
            }
            do {
                // A song that takes a while to open, such as from iCloud, shows a spinner and is named
                // on the lock screen and in the car meanwhile. Most open before that would be seen.
                let announcing = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, self.playbackID == playbackID, loadedSongID == nil else { return }
                    buffering = wantsPlayback
                    updateNowPlaying()
                }
                defer { announcing.cancel() }
                // Leave other apps' audio alone when the song starts paused.
                if autoplay { try await AudioSession.activate() }
                guard self.playbackID == playbackID else { return }
                let url = try await library.downloadedURL(song.id)
                guard self.playbackID == playbackID else { return }
                let gain = await gain(of: song.id, url: url)
                guard self.playbackID == playbackID else { return }
                do { try await player.load(id: song.id, url: url, at: start, gain: gain) } catch {
                    guard self.playbackID == playbackID else { return }
                    return skipOrFail(
                        "This audio format could not be played. Import a supported file and try again.",
                        skipping: skipping, attempts: attempts)
                }
                guard self.playbackID == playbackID else { return }
                loadedSongID = song.id
                canSeek = true
                refreshTiming()
                // Play or pause may have been pressed while the song opened.
                if wantsPlayback { try await startPlaying(playbackID, activating: !autoplay) }
                guard self.playbackID == playbackID else { return }
                syncPlaying()
                interface.levels.reset()
                refreshPreload()
                if let id = song.coverArt {
                    loadArtwork(id: id, library: library, playbackID: playbackID)
                }
            } catch is CancellationError {
            } catch LocalLibraryError.folderUnavailable where !library.foldersOpened {
                // Linked folders open in the background at launch; try once more when they're ready.
                // They're open by then, so a second failure reports normally instead of retrying.
                await library.openLinkedFolders()
                guard self.playbackID == playbackID else { return }
                // Play may have been pressed while they opened.
                loadCurrent(autoplay: wantsPlayback, at: start, skipping: skipping, attempts: attempts)
            } catch let error as LocalLibraryError {
                guard self.playbackID == playbackID else { return }
                // Linked-folder problems say what to do (reconnect the folder, or wait for iCloud).
                skipOrFail(error.localizedDescription, skipping: skipping, attempts: attempts)
            } catch {
                guard self.playbackID == playbackID else { return }
                skipOrFail(
                    "Playback could not start. Check that the imported file is still available.", skipping: skipping,
                    attempts: attempts)
            }
        }
    }

    /// Moves on to the next song after one that couldn't be played, or reports the problem once
    /// every song has been tried or the queue has run out.
    private func skipOrFail(_ message: String, skipping: Bool, attempts: Int) {
        if skipping, attempts + 1 < queue.songs.count, queue.advance() {
            loadCurrent(skipping: true, attempts: attempts + 1)
        } else {
            fail(message)
        }
    }

    /// Queues the song that would play next to crossfade in at the end of the current one, or
    /// takes it out when that changes. With crossfade off nothing is queued: the player stops
    /// at the end and `didReachEnd` starts the next song itself. Either way the next few songs
    /// are asked for from iCloud, so they're on the device before they play.
    func refreshPreload() {
        guard let loadedSongID, let song = current, loadedSongID == song.id, let library else { return }
        var lookahead = queue
        let following = error == nil && lookahead.advance(automatic: true) ? lookahead.current : nil
        let fade = following.map { crossfade(from: song, to: $0) } ?? 0
        prefetching?.cancel()
        prefetching = nil
        // Without a file this only takes out a song that no longer comes next, or fades differently.
        player.setNext(id: fade > 0 ? following?.id : nil, url: nil, crossfade: fade)
        guard let following else { return }
        var ids = [following.id]
        while ids.count < 3, lookahead.advance(automatic: true), let song = lookahead.current, !ids.contains(song.id) {
            ids.append(song.id)
        }
        prefetching = Task { [weak self, ids] in
            await library.requestDownloads(ids)
            // Reading a song that isn't on the device would hold up the player, so it's queued once it is.
            guard fade > 0, !Task.isCancelled,
                let url = try? await library.downloadedURL(
                    following.id, timeout: .seconds(3600), checkingEvery: .seconds(2)),
                !Task.isCancelled, let self
            else { return }
            let gain = knownGain(of: following.id)
            player.setNext(id: following.id, url: url, crossfade: fade, gain: gain ?? 1)
            // Read well before the song fades in.
            if gain == nil { player.setGain(await self.gain(of: following.id, url: url), for: following.id) }
        }
    }

    /// The player ran straight into the queued song: the queue moves on to match, without
    /// touching the audio.
    private func advanced(to id: String) {
        var lookahead = queue
        guard lookahead.advance(automatic: true), lookahead.current?.id == id else {
            // The queue changed under the player; start the song it expects instead.
            return next(automatic: true)
        }
        // The last song's work. Before the queue moves on, which starts fetching the songs after this one.
        cancelItemWork()
        playbackID = UUID()
        loadedSongID = id
        // Queues the song after this one.
        queue = lookahead
        timeline.reset(duration: Double(current?.duration ?? 0))
        atEnd = false
        mediaArtwork = nil
        artworkRevision = nil
        refreshTiming()
        syncPlaying()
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
        if abs(elapsed - savedPosition) >= 5 { saveSession() }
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

    /// Looks for the current album's moving cover, or stops showing it, after a change in Settings.
    func refreshMotionArtwork() {
        motionArtwork.follow(current, next: queue.upcoming.first)
        updateNowPlaying(force: true)
    }

    private func updateNowPlaying(force: Bool = false) {
        guard let song = current else { return }
        motionArtwork.follow(song, next: queue.upcoming.first)
        let rate: Float =
            timeline.pendingSeek == nil && error == nil && wantsPlayback && isPlaying && loadedSongID == song.id
            ? 1 : 0
        let state = NowPlayingPublication.State(
            playbackID: playbackID, duration: duration, rate: rate,
            artworkRevision: artworkRevision, seekID: timeline.pendingSeek?.id,
            failed: error != nil)
        guard publication.shouldPublish(state, force: force) else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artistName,
            MPMediaItemPropertyAlbumTitle: song.album ?? "", MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let mediaArtwork { info[MPMediaItemPropertyArtwork] = mediaArtwork }
        info.merge(motionArtwork.nowPlayingInfo) { $1 }
        #if SIRI
            info[MPNowPlayingInfoPropertyAppEntityIdentifiers] = SiriEntities.playing(song)
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        onNowPlayingChange()
    }

    deinit {
        clock?.invalidate()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        artworkTask?.cancel()
    }
}
