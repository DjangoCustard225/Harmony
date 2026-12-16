import AVFoundation

/// Plays songs through one audio engine, reading each file in short chunks onto a single player
/// node. The next song's chunks follow the current song's last chunk on the same node, so the
/// two meet sample for sample, with no pause and no click.
///
/// Engine work happens on a private queue; the player's methods wait for it, so they return
/// once the change is made. Events arrive on the main actor.
final class GaplessAudioPlayer: @unchecked Sendable {
    enum Event {
        /// The song queued with `setNext` began, right where the previous one ended.
        case advanced(id: String)
        /// The song played to its end with nothing queued after it.
        case ended
    }

    /// A song being read onto the node.
    private final class Track {
        let id: String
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
        private var input: AVAudioPCMBuffer?

        init(id: String, url: URL) throws {
            self.id = id
            file = try AVAudioFile(forReading: url)
            nodeRate = file.processingFormat.sampleRate
        }
        var format: AVAudioFormat { file.processingFormat }
        var duration: Double { Double(file.length) / format.sampleRate }

        /// Sets the song up to play in `output`, converting its sample rate and channels if need
        /// be. Returns false when it can't.
        func configure(output: AVAudioFormat) -> Bool {
            nodeRate = output.sampleRate
            if format.sampleRate == output.sampleRate && format.channelCount == output.channelCount {
                converter = nil
                return true
            }
            guard let converter = AVAudioConverter(from: format, to: output) else { return false }
            converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            self.converter = converter
            return true
        }

        func rewind(to frame: AVAudioFramePosition) {
            file.framePosition = frame
            converter?.reset()
        }

        /// Reads the next chunk, in the node's format. `last` is true once the song is finished.
        func read(into out: AVAudioPCMBuffer) -> Bool {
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
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let meter: AudioLevelMeter
    private let onEvent: @MainActor (Event) -> Void

    // Everything below is only touched on `queue`.
    private var format: AVAudioFormat?
    /// The playing song first, then the one queued after it.
    private var tracks: [Track] = []
    /// Bumped whenever scheduled chunks are thrown away, so their callbacks are ignored.
    private var generation = 0
    private var scheduledFrames: AVAudioFramePosition = 0
    private var inFlight = 0
    private var playing = false
    private var ended = false
    /// The node's sample time when last seen, for reading the position while paused.
    private var lastFrame: AVAudioFramePosition = 0

    init(meter: AudioLevelMeter, onEvent: @escaping @MainActor (Event) -> Void) {
        self.meter = meter
        self.onEvent = onEvent
        engine.attach(node)
        let mixer = engine.mainMixerNode
        mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [meter] buffer, _ in meter.consume(buffer) }
    }

    /// Opens the song at `seconds` in, ready to play, and drops anything queued.
    func load(id: String, url: URL, at seconds: Double = 0) throws {
        try queue.sync {
            let track = try Track(id: id, url: url)
            discardScheduled()
            tracks = [track]
            try connect(track.format)
            start(track, at: seconds)
        }
    }

    /// Queues the song to follow the current one without a gap, or takes the queued one out
    /// with nil. A song with another sample rate or channel count is converted as it plays.
    /// Returns false when nothing could be queued; the caller then starts the next song
    /// normally after `ended`.
    @discardableResult
    func setNext(id: String?, url: URL?) -> Bool {
        queue.sync {
            guard !tracks.isEmpty, !ended, let format else { return false }
            if tracks.count > 1, tracks[1].id == id { return true }
            let next: Track? = id.flatMap { id in url.flatMap { try? Track(id: id, url: $0) } }
            if let next, !next.configure(output: format) { return replaceNext(with: nil) }
            return replaceNext(with: next)
        }
    }

    func play() throws {
        try queue.sync {
            guard !tracks.isEmpty else { return }
            if !engine.isRunning { try engine.start() }
            try node.playAudio()
            playing = true
        }
    }

    func pause() {
        queue.sync {
            lastFrame = nodeFrame()
            node.pause()
            engine.pause()
            playing = false
        }
    }

    func seek(to seconds: Double) {
        queue.sync {
            guard let current = tracks.first else { return }
            let wasPlaying = playing
            discardScheduled()
            if tracks.count > 1 { tracks[1].nodeStart = nil }
            start(current, at: seconds)
            if wasPlaying { try? node.playAudio() }
        }
    }

    /// Stops and forgets every song.
    func stop() {
        queue.sync {
            discardScheduled()
            tracks = []
            engine.stop()
            playing = false
        }
    }

    /// Picks playback back up after the audio route or hardware format changed, which stops
    /// the engine.
    func recover() throws {
        try queue.sync {
            guard let current = tracks.first else { return }
            let position = currentTime(of: current)
            let wasPlaying = playing
            discardScheduled()
            format = nil
            try connect(current.format)
            _ = current.configure(output: format ?? current.format)
            if tracks.count > 1, let format, !tracks[1].configure(output: format) { tracks.removeLast() }
            if tracks.count > 1 { tracks[1].nodeStart = nil }
            start(current, at: position)
            if wasPlaying {
                try engine.start()
                try node.playAudio()
            }
        }
    }

    /// The playing song's position and length in seconds.
    var timing: (elapsed: Double, duration: Double)? {
        queue.sync {
            guard let current = tracks.first else { return nil }
            return (currentTime(of: current), current.duration)
        }
    }

    var isPlaying: Bool { queue.sync { playing } }

    // MARK: - On the queue

    private static func compatible(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
    }

    private func connect(_ trackFormat: AVAudioFormat) throws {
        if let format, Self.compatible(format, trackFormat) { return }
        // A running engine keeps the old format; it restarts on the next `play`.
        engine.stop()
        engine.disconnectNodeOutput(node)
        try engine.connectNode(node, to: engine.mainMixerNode, format: trackFormat)
        format = trackFormat
        engine.prepare()
    }

    private func discardScheduled() {
        generation += 1
        node.stop()
        scheduledFrames = 0
        inFlight = 0
        lastFrame = 0
        ended = false
    }

    private func start(_ track: Track, at seconds: Double) {
        let frame = AVAudioFramePosition(seconds * track.format.sampleRate)
        track.startFrame = min(max(0, frame), max(0, track.file.length - 1))
        track.rewind(to: track.startFrame)
        track.nodeStart = nil
        track.fullyScheduled = false
        if tracks.count > 1 {
            tracks[1].rewind(to: 0)
            tracks[1].fullyScheduled = false
        }
        feed()
    }

    private func replaceNext(with next: Track?) -> Bool {
        if tracks.count > 1 {
            if tracks[1].nodeStart != nil {
                // Its chunks are already on the node and can't be taken off one by one: start
                // over from the current position. This only happens in a song's last seconds.
                let current = tracks[0]
                let position = currentTime(of: current)
                let wasPlaying = playing
                tracks.removeLast(tracks.count - 1)
                if let next { tracks.append(next) }
                discardScheduled()
                start(current, at: position)
                if wasPlaying { try? node.playAudio() }
                return next != nil
            }
            tracks.removeLast(tracks.count - 1)
        }
        guard let next else { return false }
        tracks.append(next)
        feed()
        return true
    }

    /// Keeps a few chunks waiting on the node, moving on to the queued song when the current
    /// one has been read to its end.
    private func feed() {
        while inFlight < Self.ahead, let index = tracks.firstIndex(where: { !$0.fullyScheduled }) {
            let track = tracks[index]
            guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunk) else {
                return
            }
            let last = track.read(into: buffer)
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
            let generation = generation
            let id = track.id
            node.scheduleBuffer(buffer, completionCallbackType: last ? .dataPlayedBack : .dataConsumed) {
                [weak self] _ in
                self?.queue.async { self?.finished(chunkOf: id, last: last, generation: generation) }
            }
        }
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
                lastFrame = nodeFrame()
                event = .ended
            }
            let onEvent = onEvent
            Task { @MainActor in onEvent(event) }
        }
        feed()
    }

    private func nodeFrame() -> AVAudioFramePosition {
        guard let time = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: time) else {
            return lastFrame
        }
        lastFrame = playerTime.sampleTime
        return lastFrame
    }

    private func currentTime(of track: Track) -> Double {
        let from = Double(track.startFrame) / track.format.sampleRate
        guard let start = track.nodeStart else { return from }
        return min(track.duration, from + Double(max(0, nodeFrame() - start)) / track.nodeRate)
    }
}
