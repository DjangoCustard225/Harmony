import AVFoundation
import Accelerate
import os

/// Plays songs through one audio engine, reading each file in short chunks that a source node
/// plays one after another. Every song is converted to the output's sample rate, so the engine
/// never restarts between songs; seeks, song changes and pauses fade over a few milliseconds
/// instead of cutting the sound off. A song queued with `setNext` crossfades in: the last
/// seconds of one song are mixed into the first seconds of the next as they're read, silence
/// and the tail of a fade-out are skipped, and the basslines trade places halfway so they
/// never pile up.
///
/// Engine work happens on a private queue. Pausing and seeking wait for it, so they return once the
/// change is made. Starting the audio hardware and opening files can take longer than a frame, so
/// they don't, and neither does reading `timing` or `isPlaying`, which the interface does all the
/// time. Events arrive on the main actor.
final class CrossfadePlayer: @unchecked Sendable {
    enum Event {
        /// The song queued with `setNext` began fading in.
        case advanced(id: String)
        /// The song played to its end with nothing queued after it.
        case ended
    }

    /// A song being read onto the node.
    private final class Track {
        let id: String
        let url: URL
        let file: AVAudioFile
        /// The frame of the file where reading began.
        var startFrame: AVAudioFramePosition = 0
        /// The node's sample time where this song's first chunk plays, once it's scheduled.
        var nodeStart: AVAudioFramePosition?
        var fullyScheduled = false
        /// Converts the song to the format the node plays, when it differs from the file's.
        var converter: AVAudioConverter?
        /// The sample rate of the frames this song puts on the node.
        var nodeRate: Double
        /// Frames read so far, in the node's rate, counted from the start of the song.
        var produced: AVAudioFramePosition = 0
        /// How long this song should fade in over the end of the previous one, in node frames.
        var overlap: AVAudioFramePosition = 0
        /// The crossfade asked for, before it's shortened to fit short songs.
        var requestedOverlap: AVAudioFramePosition = 0
        /// The crossfade worked out for this song, before a seek may have made it too late.
        var plannedOverlap: AVAudioFramePosition = 0
        /// Whether the fade into this song has been fitted to the music at both ends.
        var planned = false
        /// Whether this song began over the end of the previous one and is fading in.
        var crossfading = false
        /// `produced` where the fade in began.
        var fadeOrigin: AVAudioFramePosition = 0
        /// How the song ends, once it has been measured.
        var ending: Analysis.Ending?
        /// Where the song's first sound is, in file frames, once it has been measured.
        var intro: AVAudioFramePosition?
        /// Where a crossfade out of the song ends, in file frames.
        var audibleEnd: AVAudioFramePosition?
        /// Splits off the bass while the song is in a crossfade, one filter per channel.
        var lows: [LowPass] = []
        private var input: AVAudioPCMBuffer?
        /// The song's volume, from its ReplayGain tags.
        var gain: Float
        /// The volume of the last chunk read; a change glides over the next one.
        private var lastGain: Float

        init(id: String, url: URL, gain: Float) throws {
            self.id = id
            self.gain = gain
            lastGain = gain
            self.url = url
            file = try AVAudioFile(forReading: url)
            nodeRate = file.processingFormat.sampleRate
        }
        var format: AVAudioFormat { file.processingFormat }
        var duration: Double { Double(file.length) / format.sampleRate }
        /// The song's length in the node's rate.
        var outLength: AVAudioFramePosition { AVAudioFramePosition(Double(file.length) * nodeRate / format.sampleRate) }
        /// Where a crossfade out of this song ends, in the node's rate.
        var fadeEnd: AVAudioFramePosition { toNode(audibleEnd ?? file.length) }
        func toNode(_ frame: AVAudioFramePosition) -> AVAudioFramePosition {
            AVAudioFramePosition(Double(frame) * nodeRate / format.sampleRate)
        }

        func resetFilters(channels: AVAudioChannelCount) {
            lows = (0..<Int(channels)).map { _ in LowPass(cutoff: 180, rate: nodeRate) }
        }

        /// Sets the song up to play in `output`, converting its sample rate and channels if need
        /// be. Returns false when it can't.
        func configure(output: AVAudioFormat) -> Bool {
            nodeRate = output.sampleRate
            if format.sampleRate == output.sampleRate && format.channelCount == output.channelCount {
                converter = nil
                return true
            }
            guard let converter = AVAudioConverter(from: format, to: output) else { return false }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            self.converter = converter
            return true
        }

        func rewind(to frame: AVAudioFramePosition) {
            file.framePosition = frame
            converter?.reset()
            produced = toNode(frame)
            crossfading = false
        }

        /// Reads the next chunk, in the node's format. `last` is true once the song is finished.
        func read(into out: AVAudioPCMBuffer) -> Bool {
            let last = decode(into: out)
            applyGain(to: out)
            produced += AVAudioFramePosition(out.frameLength)
            return last
        }

        private func applyGain(to buffer: AVAudioPCMBuffer) {
            let from = lastGain, frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { return }
            lastGain = gain
            guard gain != 1 || from != 1 else { return }
            for channel in 0..<Int(buffer.format.channelCount) {
                var start = from
                var step = (gain - from) / Float(frames)
                vDSP_vrampmul(channels[channel], 1, &start, &step, channels[channel], 1, vDSP_Length(frames))
                // Tags without a peak can raise a song past full scale.
                guard max(gain, from) > 1 else { continue }
                for frame in 0..<frames { channels[channel][frame] = CrossfadePlayer.limit(channels[channel][frame]) }
            }
        }

        private func decode(into out: AVAudioPCMBuffer) -> Bool {
            out.frameLength = 0
            guard let converter else {
                do { try file.read(into: out, frameCount: out.frameCapacity) } catch { out.frameLength = 0 }
                return out.frameLength < out.frameCapacity || file.framePosition >= file.length
            }
            if input == nil {
                input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 131_072)
            }
            guard let input else { return true }
            var failure: NSError?
            let status = converter.convert(to: out, error: &failure) { wanted, status in
                input.frameLength = 0
                let frames = min(wanted, input.frameCapacity)
                if self.file.framePosition < self.file.length, frames > 0,
                    (try? self.file.read(into: input, frameCount: frames)) != nil, input.frameLength > 0
                {
                    status.pointee = .haveData
                    return input
                }
                status.pointee = .endOfStream
                return nil
            }
            return status == .endOfStream || status == .error || failure != nil
        }
    }

    private static let chunk: AVAudioFrameCount = 16_384
    /// Chunks waiting on the node, about a second and a half of audio.
    private static let ahead = 4

    private let queue = DispatchQueue(label: "app.harmony.music.audio", qos: .userInitiated)
    /// Measures songs for crossfades away from `queue`, so reading never waits on it.
    private let analysis = DispatchQueue(label: "app.harmony.music.analysis", qos: .utility)
    /// Made with the first song: starting up the audio hardware would slow the app's launch.
    private var engine: AVAudioEngine?
    private var node: AVAudioSourceNode?
    private let output = Output()
    /// Collects played chunks from `output` while playing.
    private var poller: DispatchSourceTimer?
    /// How often `poller` runs now; nil before it has been set.
    private var pollsOften: Bool?
    private let meter: AudioLevelMeter
    private let equalizer: EqualizerUnit
    private let onEvent: @MainActor (Event) -> Void

    /// What `timing` and `isPlaying` report, kept up to date by `publishStatus()`.
    private struct Status {
        var playing = false
        var hasSong = false
        /// Where the song's reading began and its length, in seconds.
        var origin = 0.0
        var duration = 0.0
        /// Where the song begins on the node, once it's scheduled.
        var nodeStart: AVAudioFramePosition?
        var nodeRate = 1.0
        /// The jump these belong to, matched against `Output.position`.
        var generation = 0
        /// Songs being unloaded; until they're gone the player already reports no song.
        var unloading = 0
        /// Pauses `queue` hasn't come to yet; the player already reports that it isn't playing.
        var pausing = 0
    }
    private let status = OSAllocatedUnfairLock(initialState: Status())

    // Everything below is only touched on `queue`.
    private var format: AVAudioFormat?
    /// The previous song, while its last seconds are mixed under the start of the current one.
    private var fading: Track?
    /// The playing song first, then the one queued after it.
    private var tracks: [Track] = []
    /// Bumped whenever scheduled chunks are thrown away, so their callbacks are ignored.
    private var generation = 0
    private var scheduledFrames: AVAudioFramePosition = 0
    private var inFlight = 0
    private var playing = false
    private var ended = false
    /// Set when playback jumps: the next chunk is kept short so it's ready at once, and it
    /// takes over from what's playing with a short crossfade.
    private var quickStart = false
    /// Whether the next chunk replaces everything `output` holds.
    private var replacing = false

    init(meter: AudioLevelMeter, equalizer: EqualizerUnit, onEvent: @escaping @MainActor (Event) -> Void) {
        self.meter = meter
        self.equalizer = equalizer
        self.onEvent = onEvent
    }

    /// Opens the song at `seconds` in, ready to play, and drops anything queued. Opening a file
    /// can be slow, for example in a cloud folder, so it happens off the main thread; loads run
    /// in the order they're asked for.
    func load(id: String, url: URL, at seconds: Double = 0, gain: Float = 1) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(
                    with: Result {
                        defer { self.publishStatus() }
                        let track = try Track(id: id, url: url, gain: gain)
                        try self.connect()
                        guard let format = self.format, track.configure(output: format) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        self.discardScheduled()
                        self.quickStart = true
                        self.tracks = [track]
                        self.start(track, at: seconds)
                    })
            }
        }
    }

    /// Starts over with a new engine after iOS resets its audio services, which leaves the old
    /// one unusable, and carries on from the same place.
    func rebuild() async throws {
        queue.async { [self] in
            engine?.mainMixerNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
            node = nil
            format = nil
        }
        try await recover()
    }

    /// Queues the song to crossfade in at the end of the current one, or takes the queued one
    /// out with nil. A song with another sample rate or channel count is converted as it plays.
    /// When it can't be opened nothing is queued, and the caller starts the next song after `ended`.
    /// Without `url`, a song already queued just the same stays, and any other is taken out.
    ///
    /// `crossfade` is how many seconds the two songs overlap at most.
    func setNext(id: String?, url: URL?, crossfade: Double = 0, gain: Float = 1) {
        queue.async { [self] in
            guard let current = tracks.first, !ended, let format else { return }
            let overlap = AVAudioFramePosition(max(0, crossfade) * format.sampleRate)
            if tracks.count > 1, tracks[1].id == id, tracks[1].requestedOverlap == overlap { return }
            defer { publishStatus() }
            guard let id, let url, let next = try? Track(id: id, url: url, gain: gain),
                next.configure(output: format)
            else { return replaceNext(with: nil) }
            next.requestedOverlap = overlap
            next.planned = overlap == 0
            replaceNext(with: next)
            if !next.planned { measure(next, after: current) }
        }
    }

    /// Changes a loaded or queued song's volume, heard within about a second.
    func setGain(_ gain: Float, for id: String) {
        queue.async { for track in self.tracks where track.id == id { track.gain = gain } }
    }

    /// Starts playing and then calls `completion`, without waiting for the audio hardware. A pause
    /// asked for after this call comes after it.
    func play(_ completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        queue.async { completion(Result { try self.startPlaying() }) }
    }

    private func startPlaying() throws {
        guard !tracks.isEmpty, let engine else { return }
        if !engine.isRunning { try engine.start() }
        output.resume()
        playing = true
        publishStatus()
        startPolling()
    }

    /// Falls silent right away, even while `queue` is busy, such as opening the next song.
    func pause() {
        output.pause()
        status.withLock {
            $0.playing = false
            $0.pausing += 1
        }
        queue.async { [self] in
            // Again, for a start that was still waiting.
            output.pause()
            playing = false
            status.withLock { $0.pausing -= 1 }
            publishStatus()
            stopPolling()
            // Let the fade out play before the engine stops.
            queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, !self.playing else { return }
                self.engine?.pause()
            }
        }
    }

    /// Moves to `seconds` in, and calls `completion` once the audio there is ready.
    func seek(to seconds: Double, completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            defer { completion() }
            guard let current = tracks.first else { return }
            discardScheduled()
            if tracks.count > 1 { tracks[1].nodeStart = nil }
            quickStart = true
            start(current, at: seconds)
            publishStatus()
        }
    }

    /// Stops and forgets every song.
    func stop() { queue.sync { forgetSongs() } }

    /// The same without waiting, for making way for another song. `timing` and `isPlaying` say it's
    /// gone from now on.
    func unload() {
        status.withLock { $0 = Status(unloading: $0.unloading + 1, pausing: $0.pausing) }
        queue.async { [self] in
            forgetSongs()
            status.withLock { $0.unloading -= 1 }
        }
    }

    private func forgetSongs() {
        discardScheduled()
        output.clear()
        tracks = []
        engine?.stop()
        playing = false
        publishStatus()
        stopPolling()
    }

    /// Picks playback back up after the audio route or hardware format changed, which stops
    /// the engine.
    func recover() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result { try self.restart() }) }
        }
    }

    private func restart() throws {
        guard let current = tracks.first else { return }
        defer { publishStatus() }
        let position = currentTime(of: current)
        let wasPlaying = playing
        discardScheduled()
        format = nil
        try connect()
        guard let format, current.configure(output: format) else { throw CocoaError(.fileReadCorruptFile) }
        if tracks.count > 1, !tracks[1].configure(output: format) { tracks.removeLast() }
        if tracks.count > 1 { tracks[1].nodeStart = nil }
        start(current, at: position)
        if wasPlaying {
            try engine?.start()
            output.resume()
        }
    }

    /// The playing song's position and length in seconds; nil without a song, or for the moment a
    /// jump takes.
    var timing: (elapsed: Double, duration: Double)? {
        let status = status.withLock { $0 }
        guard status.hasSong else { return nil }
        guard let start = status.nodeStart else { return (status.origin, status.duration) }
        let position = output.position
        guard position.generation == status.generation else { return nil }
        let elapsed = status.origin + Double(max(0, position.frames - start)) / status.nodeRate
        return (min(status.duration, elapsed), status.duration)
    }

    var isPlaying: Bool { status.withLock { $0.playing } }

    // MARK: - On the queue

    private func publishStatus() {
        var value = Status(playing: playing, generation: generation)
        if let current = tracks.first {
            value.hasSong = true
            value.origin = Double(current.startFrame) / current.format.sampleRate
            value.duration = current.duration
            value.nodeStart = current.nodeStart
            value.nodeRate = current.nodeRate
        }
        status.withLock { [value] in
            guard $0.unloading == 0 else { return }
            let pausing = $0.pausing
            $0 = value
            $0.pausing = pausing
            if pausing > 0 { $0.playing = false }
        }
    }

    private static func compatible(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
    }

    /// Sets the engine up to play at the output's sample rate, in stereo, unless it already does.
    private func connect() throws {
        let engine = engine ?? makeEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard let wanted = AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48_000, channels: 2) else {
            throw CocoaError(.featureUnsupported)
        }
        if let format, node != nil, Self.compatible(format, wanted) { return }
        engine.stop()
        if let node { engine.detach(node) }
        let output = output
        equalizer.prepare(rate: wanted.sampleRate)
        let node = AVAudioSourceNode(format: wanted) { [equalizer] _, _, frames, list in
            output.render(into: list, frames: Int(frames))
            equalizer.process(list, frames: Int(frames))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: wanted)
        self.node = node
        format = wanted
        output.reset(fadeFrames: Int(wanted.sampleRate * 0.005))
        engine.prepare()
    }

    private func makeEngine() -> AVAudioEngine {
        let engine = AVAudioEngine()
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [meter] buffer, _ in
            meter.consume(buffer)
        }
        self.engine = engine
        return engine
    }

    /// Forgets the chunks handed to `output`; the next one replaces them.
    private func discardScheduled() {
        generation += 1
        scheduledFrames = 0
        inFlight = 0
        ended = false
        fading = nil
        replacing = true
    }

    private func startPolling() {
        guard poller == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.poll() }
        poller = timer
        pollsOften = nil
        pace()
        timer.resume()
    }

    /// Checks often while a song's last chunks play, so the next one follows promptly. The rest of the time
    /// several chunks are waiting, so once or twice per chunk is enough and lets the processor rest.
    private func pace() {
        let often = tracks.first?.fullyScheduled ?? true
        guard let poller, often != pollsOften else { return }
        pollsOften = often
        // Chunks are shorter at high sample rates.
        let chunk = Double(Self.chunk) / (format?.sampleRate ?? 48_000)
        let interval = often ? 0.02 : min(0.2, chunk * 0.6)
        poller.schedule(
            deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * (often ? 250 : 200)))
        )
    }

    private func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    private func poll() {
        for chunk in output.takePlayed() { finished(chunkOf: chunk.id, last: chunk.last, generation: chunk.generation) }
        pace()
    }

    private func start(_ track: Track, at seconds: Double) {
        let frame = AVAudioFramePosition(seconds * track.format.sampleRate)
        track.startFrame = min(max(0, frame), max(0, track.file.length - 1))
        track.rewind(to: track.startFrame)
        track.nodeStart = nil
        track.fullyScheduled = false
        if tracks.count > 1 {
            let next = tracks[1]
            next.rewind(to: next.startFrame)
            next.fullyScheduled = false
            next.overlap = next.plannedOverlap
        }
        fading = nil
        feed()
    }

    private func replaceNext(with next: Track?) {
        if tracks.count > 1 {
            if tracks[1].nodeStart != nil {
                // Its chunks are already on the node and can't be taken off one by one: start
                // over from the current position. This only happens in a song's last seconds.
                let current = tracks[0]
                let position = currentTime(of: current)
                tracks.removeLast(tracks.count - 1)
                if let next { tracks.append(next) }
                discardScheduled()
                quickStart = true
                return start(current, at: position)
            }
            tracks.removeLast(tracks.count - 1)
        }
        guard let next else { return }
        tracks.append(next)
        feed()
    }

    /// Keeps a few chunks waiting on the node, moving on to the queued song when the current
    /// one has been read to its end, or to where a crossfade begins.
    private func feed() {
        while inFlight < Self.ahead, let index = tracks.firstIndex(where: { !$0.fullyScheduled }), let format {
            let track = tracks[index]
            let next = tracks.indices.contains(index + 1) ? tracks[index + 1] : nil
            // With a crossfade, the song's chunks stop where the next one starts fading in; the
            // rest of it is mixed under the next song's first chunks.
            var capacity = quickStart ? 4096 : Self.chunk
            var fadeStart = false
            if fading == nil, let next, !next.planned,
                track.outLength - next.requestedOverlap - track.produced <= 2 * AVAudioFramePosition(Self.chunk)
            {
                // The songs haven't been measured in time: fade over the very ends of the files.
                plan(next, after: track)
            }
            if fading == nil, let next, next.overlap > 0 {
                var left = track.fadeEnd - next.overlap - track.produced
                if left <= 0 {
                    // Already where the fade should have begun, after a seek or a late change:
                    // fade over the time that's left, however short.
                    let lead = AVAudioFramePosition(min(capacity, 4096))
                    let rest = track.fadeEnd - track.produced - lead
                    next.overlap = rest >= AVAudioFramePosition(format.sampleRate / 10) ? rest : 0
                    left = next.overlap > 0 ? lead : 0
                }
                // Cut this chunk where the fade begins, if it reaches that far.
                if left > 0, left <= AVAudioFramePosition(capacity) {
                    capacity = min(capacity, AVAudioFrameCount(left))
                    fadeStart = true
                }
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            let from = track.produced
            var last = track.read(into: buffer)
            if fadeStart, !last, let next {
                last = true
                fading = track
                track.resetFilters(channels: format.channelCount)
                next.resetFilters(channels: format.channelCount)
                next.fadeOrigin = next.produced
                next.crossfading = true
            }
            if track.crossfading, track !== fading { mix(into: buffer, of: track, from: from) }
            if track.nodeStart == nil { track.nodeStart = scheduledFrames }
            if last { track.fullyScheduled = true }
            if buffer.frameLength == 0 {
                guard last else { return }
                // A finished song needs a final buffer to report its end: one silent frame.
                for channel in 0..<Int(format.channelCount) { buffer.floatChannelData?[channel][0] = 0 }
                buffer.frameLength = 1
            }
            scheduledFrames += AVAudioFramePosition(buffer.frameLength)
            inFlight += 1
            output.enqueue(Output.Chunk(buffer, id: track.id, last: last, generation: generation), replacing: replacing)
            replacing = false
            if quickStart {
                // Read the rest once playback is under way.
                quickStart = false
                queue.async { [weak self] in self?.feed() }
                return
            }
        }
    }

    /// Measures how `current` ends and where `next` begins, then fits the crossfade to them.
    private func measure(_ next: Track, after current: Track) {
        let ending = current.ending
        let urls = (current.url, next.url)
        analysis.async { [weak self] in
            let measured = ending ?? Analysis.ending(of: urls.0)
            let intro = Analysis.start(of: urls.1)
            self?.queue.async {
                guard let self else { return }
                current.ending = current.ending ?? measured
                next.intro = intro
                guard self.tracks.count > 1, self.tracks[0] === current, self.tracks[1] === next else { return }
                self.plan(next, after: current)
            }
        }
    }

    /// Fits the crossfade into `next` to the music, as far as it has been measured: it ends
    /// where `current` has gone quiet and starts `next` at its first sound, then shortens it
    /// to fit short songs.
    private func plan(_ next: Track, after current: Track) {
        guard !next.planned else { return }
        next.planned = true
        let ending = current.ending ?? Analysis.Ending()
        // Once the song has faded well down, the next one comes in over what's left of it.
        let requested = AVAudioFramePosition(
            Double(next.requestedOverlap) / current.nodeRate * current.format.sampleRate)
        current.audibleEnd = min(ending.audible ?? current.file.length, ending.faded.map { $0 + requested } ?? .max)
        if let intro = next.intro, next.nodeStart == nil, next.produced == next.toNode(next.startFrame) {
            next.startFrame = intro
            next.rewind(to: intro)
        }
        // A crossfade never takes more than half of either song.
        let rest = next.outLength - next.toNode(next.startFrame)
        next.overlap = min(next.requestedOverlap, current.fadeEnd / 2, rest / 2)
        next.plannedOverlap = next.overlap
    }

    /// Fades `track` in over the end of the previous song, which fades out beneath it. The
    /// treble crosses with equal-power curves, which keep the loudness steady; the bass is
    /// handed over in a short swap halfway through, so the two basslines and kick drums never
    /// play at once and the songs blend instead of piling up.
    private func mix(into buffer: AVAudioPCMBuffer, of track: Track, from: AVAudioFramePosition) {
        let overlap = max(1, Double(track.overlap))
        let frames = Int(buffer.frameLength)
        let at = from - track.fadeOrigin
        let channelCount = Int(buffer.format.channelCount)
        guard frames > 0, let channels = buffer.floatChannelData, track.lows.count == channelCount else { return }
        var under: AVAudioPCMBuffer?
        let outgoing = fading
        if let fading, let format, let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) {
            if fading.read(into: tail) || at + AVAudioFramePosition(frames) >= track.overlap { self.fading = nil }
            under = tail
        }
        let tail = under?.floatChannelData
        let tailFrames = Int(under?.frameLength ?? 0)
        // The swap takes a fifth of the fade, at least 0.3 s so it never thumps.
        let swap = min(0.5, max(0.2, 0.3 * track.nodeRate / overlap))
        for frame in 0..<frames {
            let progress = min(1, Double(at + AVAudioFramePosition(frame)) / overlap)
            let fadeIn = Float(sin(progress * .pi / 2))
            let fadeOut = Float(cos(progress * .pi / 2))
            let s = Self.smoothstep((progress - 0.5) / swap + 0.5)
            let bassIn = Float(sin(s * .pi / 2))
            let bassOut = Float(cos(s * .pi / 2))
            for channel in 0..<channelCount {
                let sample = channels[channel][frame]
                let low = track.lows[channel].process(sample)
                let rising = (sample - low) * fadeIn + low * bassIn
                if frame < tailFrames, let tail, let outgoing, channel < outgoing.lows.count {
                    let old = tail[channel][frame]
                    let oldLow = outgoing.lows[channel].process(old)
                    channels[channel][frame] = Self.limit(rising + (old - oldLow) * fadeOut + oldLow * bassOut)
                } else {
                    channels[channel][frame] = rising
                }
            }
        }
        if at + AVAudioFramePosition(frames) >= track.overlap { track.crossfading = false }
    }

    private static func smoothstep(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// Rounds off peaks where two loud songs overlap, instead of letting them clip.
    fileprivate static func limit(_ x: Float) -> Float {
        let size = abs(x)
        guard size > 0.95 else { return x }
        let y = 0.95 + 0.05 * tanh((size - 0.95) / 0.05)
        return x < 0 ? -y : y
    }

    private func finished(chunkOf id: String, last: Bool, generation: Int) {
        guard generation == self.generation else { return }
        inFlight -= 1
        if last, let index = tracks.firstIndex(where: { $0.id == id }), index == 0 {
            let event: Event
            if tracks.count > 1, tracks[1].nodeStart != nil {
                tracks.removeFirst()
                event = .advanced(id: tracks[0].id)
            } else {
                ended = true
                playing = false
                stopPolling()
                event = .ended
            }
            let onEvent = onEvent
            Task { @MainActor in onEvent(event) }
        }
        feed()
        publishStatus()
    }

    private func currentTime(of track: Track) -> Double {
        let from = Double(track.startFrame) / track.format.sampleRate
        guard let start = track.nodeStart else { return from }
        return min(track.duration, from + Double(max(0, output.position.frames - start)) / track.nodeRate)
    }
}

/// The chunks waiting to play, shared with the audio render thread. The render thread only
/// copies samples and sets played chunks aside; anything that allocates happens on the player's
/// queue, so playback never waits on it.
private final class Output: @unchecked Sendable {
    struct Chunk {
        let buffer: AVAudioPCMBuffer
        let data: UnsafePointer<UnsafeMutablePointer<Float>>
        let frames: Int
        let channels: Int
        let id: String
        let last: Bool
        let generation: Int

        init(_ buffer: AVAudioPCMBuffer, id: String, last: Bool, generation: Int) {
            self.buffer = buffer
            data = UnsafePointer(buffer.floatChannelData!)
            frames = Int(buffer.frameLength)
            channels = Int(buffer.format.channelCount)
            self.id = id
            self.last = last
            self.generation = generation
        }
    }

    private struct State {
        var chunks: [Chunk] = []
        /// Frames of the first chunk already played.
        var offset = 0
        /// What was playing before a jump, faded out under the start of the new audio.
        var outgoing: [Chunk] = []
        var outgoingIndex = 0
        var outgoingOffset = 0
        var outgoingLeft = 0
        var played: [Chunk] = []
        /// Frames played since the last jump, and which jump that was.
        var frames: Int64 = 0
        var generation = 0
        var playing = false
        var gain: Float = 0
        var target: Float = 1
        var fadeFrames = 240
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Frames played since the last jump, which `generation` tells apart.
    var position: (frames: Int64, generation: Int) { state.withLockUnchecked { ($0.frames, $0.generation) } }

    func reset(fadeFrames: Int) {
        state.withLockUnchecked { state in
            state = State()
            state.fadeFrames = max(1, fadeFrames)
            state.played.reserveCapacity(64)
        }
    }

    /// Adds a chunk after the others, or in place of them: then whatever was playing fades out
    /// as the new chunk fades in.
    func enqueue(_ chunk: Chunk, replacing: Bool) {
        state.withLockUnchecked { state in
            guard replacing else {
                state.chunks.append(chunk)
                return
            }
            if state.playing, !state.chunks.isEmpty {
                state.outgoing = state.chunks
                state.outgoingIndex = 0
                state.outgoingOffset = state.offset
                state.outgoingLeft = state.fadeFrames
                state.gain = 0
            } else {
                state.outgoing = []
                state.outgoingLeft = 0
            }
            state.chunks = [chunk]
            state.offset = 0
            state.frames = 0
            state.generation = chunk.generation
        }
    }

    func clear() {
        state.withLockUnchecked { state in
            state.chunks = []
            state.outgoing = []
            state.outgoingLeft = 0
            state.offset = 0
            state.frames = 0
        }
    }

    /// Fades in and plays.
    func resume() {
        state.withLockUnchecked { state in
            state.playing = true
            state.target = 1
        }
    }

    /// Fades out, then holds the position until `resume`.
    func pause() {
        state.withLockUnchecked { $0.target = 0 }
    }

    /// Hands over the chunks played since the last call.
    func takePlayed() -> [Chunk] {
        state.withLockUnchecked { state in
            let played = state.played
            state.played.removeAll(keepingCapacity: true)
            if state.outgoingLeft == 0, !state.outgoing.isEmpty { state.outgoing = [] }
            return played
        }
    }

    /// Fills the output, on the render thread.
    func render(into list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let out = UnsafeMutableAudioBufferListPointer(list)
        for buffer in out where buffer.mData != nil { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
        let channels = out.count
        guard channels > 0 else { return }
        state.withLockUnchecked { state in
            guard state.playing else { return }
            let step = 1 / Float(state.fadeFrames)
            var index = 0
            playing: while index < frames, let chunk = state.chunks.first {
                let end = min(chunk.frames, state.offset + frames - index)
                while state.offset < end {
                    if state.target == 0, state.gain <= 0 {
                        state.playing = false
                        break playing
                    }
                    if state.gain < state.target {
                        state.gain = min(state.target, state.gain + step)
                    } else if state.gain > state.target {
                        state.gain = max(state.target, state.gain - step)
                    }
                    for channel in 0..<channels {
                        let source = chunk.data[min(channel, chunk.channels - 1)]
                        out[channel].mData?.assumingMemoryBound(to: Float.self)[index] =
                            source[state.offset] * state.gain
                    }
                    state.offset += 1
                    state.frames += 1
                    index += 1
                }
                if state.offset >= chunk.frames {
                    state.played.append(chunk)
                    state.chunks.removeFirst()
                    state.offset = 0
                }
            }
            // The audio from before a jump, fading out.
            index = 0
            while index < frames, state.outgoingLeft > 0, state.outgoingIndex < state.outgoing.count {
                let chunk = state.outgoing[state.outgoingIndex]
                guard state.outgoingOffset < chunk.frames else {
                    state.outgoingIndex += 1
                    state.outgoingOffset = 0
                    continue
                }
                let gain = Float(state.outgoingLeft) / Float(state.fadeFrames)
                for channel in 0..<channels {
                    let source = chunk.data[min(channel, chunk.channels - 1)]
                    out[channel].mData?.assumingMemoryBound(to: Float.self)[index] +=
                        source[state.outgoingOffset] * gain
                }
                state.outgoingOffset += 1
                state.outgoingLeft -= 1
                index += 1
            }
            if state.outgoingIndex >= state.outgoing.count { state.outgoingLeft = 0 }
        }
    }
}

/// A two-pole low-pass filter (Butterworth), used to split the bass from the rest.
struct LowPass {
    private let b0: Double, b1: Double, a1: Double, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(cutoff: Double, rate: Double) {
        let w = 2 * Double.pi * cutoff / rate
        let alpha = sin(w) / 2.0.squareRoot()  // Q = 1/√2
        let a0 = 1 + alpha
        b0 = (1 - cos(w)) / 2 / a0
        b1 = (1 - cos(w)) / a0
        a1 = -2 * cos(w) / a0
        a2 = (1 - alpha) / a0
    }

    mutating func process(_ sample: Float) -> Float {
        let x = Double(sample)
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b0 * x - a2 * y
        return Float(y)
    }
}

/// Measures how loud songs are at their start and end, to time crossfades.
enum Analysis {
    /// Loudness every 50 ms over `seconds` of the file, in decibels, with the frame where it
    /// begins and the window length. It's measured from the start, or with `atEnd` up to the
    /// end, leaving out the last `skipping` seconds.
    private static func levels(of url: URL, seconds: Double, atEnd: Bool, skipping: Double = 0)
        -> (decibels: [Float], first: AVAudioFramePosition, window: AVAudioFramePosition)?
    {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let window = max(1, Int(rate * 0.05))
        let available = atEnd ? max(0, file.length - AVAudioFramePosition(skipping * rate)) : file.length
        let span = min(available, AVAudioFramePosition(seconds * rate))
        let first = atEnd ? available - span : 0
        file.framePosition = first
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(window * 64))
        else { return nil }
        var decibels: [Float] = []
        var remaining = span
        while remaining > 0 {
            let wanted = AVAudioFrameCount(min(remaining, AVAudioFramePosition(buffer.frameCapacity)))
            guard (try? file.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0,
                let data = buffer.floatChannelData
            else { break }
            remaining -= AVAudioFramePosition(buffer.frameLength)
            let channels = Int(buffer.format.channelCount)
            for start in stride(from: 0, to: Int(buffer.frameLength) - window + 1, by: window) {
                var power: Float = 0
                for channel in 0..<channels {
                    var meanSquare: Float = 0
                    vDSP_measqv(data[channel] + start, 1, &meanSquare, vDSP_Length(window))
                    power += meanSquare
                }
                decibels.append(10 * log10(power / Float(channels) + 1e-12))
            }
        }
        return (decibels, first, AVAudioFramePosition(window))
    }

    struct Ending {
        /// Just after the song's last sound; nil when its ending is silent throughout.
        var audible: AVAudioFramePosition?
        /// Where its fade-out or final decay has dropped 18 dB below the loudest part of the
        /// ending, if the song keeps sounding after that for at most 20 seconds.
        var faded: AVAudioFramePosition?
    }

    /// Measures how a song ends, looking back through up to 10 minutes of silence at its end.
    static func ending(of url: URL) -> Ending {
        var skipping = 0.0
        while skipping <= 600,
            let (decibels, first, window) = levels(of: url, seconds: 30, atEnd: true, skipping: skipping),
            !decibels.isEmpty
        {
            if let ending = ending(decibels, first: first, window: window) { return ending }
            if first == 0 { break }
            skipping += 30
        }
        return Ending()
    }

    /// Finds the last sound and the end of the fade-out in one stretch of loudness, or nil when
    /// it's silent throughout.
    private static func ending(_ decibels: [Float], first: AVAudioFramePosition, window: AVAudioFramePosition)
        -> Ending?
    {
        // The loudness averaged over a second around each moment.
        var sums = [0.0]
        for level in decibels { sums.append(sums[sums.count - 1] + pow(10, Double(level) / 10)) }
        let smooth = decibels.indices.map { index -> Float in
            let low = max(0, index - 10)
            let high = min(decibels.count, index + 11)
            return Float(10 * log10((sums[high] - sums[low]) / Double(high - low) + 1e-12))
        }
        guard let loudest = smooth.max(), loudest > -70,
            let audible = decibels.lastIndex(where: { $0 > max(-60, loudest - 50) })
        else { return nil }
        var ending = Ending(audible: first + AVAudioFramePosition(audible + 1) * window)
        if let faded = smooth.lastIndex(where: { $0 >= loudest - 18 }), faded < audible, audible - faded <= 400 {
            ending.faded = first + AVAudioFramePosition(faded + 1) * window
        }
        return ending
    }

    /// The frame just before a song's first sound, skipping up to 6 seconds of silence.
    static func start(of url: URL) -> AVAudioFramePosition {
        guard let (decibels, _, window) = levels(of: url, seconds: 6, atEnd: false),
            let sound = decibels.firstIndex(where: { $0 > -55 })
        else { return 0 }
        return AVAudioFramePosition(max(0, sound - 1)) * window
    }
}
