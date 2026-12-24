import AVFoundation
import HarmonyCore
import Observation

/// Measures how loud songs are, so ReplayGain also works for songs without its tags. Measurements are
/// saved beside the library, by content hash, so each file is only measured once.
@MainActor
@Observable
final class LoudnessStore {
    /// How far measuring the library has come; nil when it isn't running.
    private(set) var progress: (done: Int, total: Int)?
    /// Nil until the saved measurements have been read.
    @ObservationIgnored private var values: [String: Loudness]?
    /// Songs that are silent or can't be read, which aren't tried again until the next launch.
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var measuring: [String: Task<Loudness?, Never>] = [:]
    @ObservationIgnored private var sweep: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var unsaved = false

    private nonisolated static func key(_ track: LocalTrack) -> String { track.fingerprint?.sha256 ?? track.id }

    /// The song's gains from its measurement, or nil when it has none. The album's gain needs all of
    /// `album`, and is left out until then.
    func gain(of track: LocalTrack, album: [LocalTrack] = []) -> ReplayGain? {
        guard let values, let song = values[Self.key(track)] else { return nil }
        let keys = album.map(Self.key).filter { !failed.contains($0) }
        let measured = keys.compactMap { values[$0] }
        return ReplayGain(measured: song, album: measured.count == keys.count ? measured : [])
    }

    /// Measures a song now, unless it already has been.
    func measure(_ track: LocalTrack, url: URL, priority: TaskPriority = .userInitiated) async {
        await load()
        let key = Self.key(track)
        guard values?[key] == nil, !failed.contains(key) else { return }
        let task = measuring[key] ?? Task.detached(priority: priority) { try? Self.loudness(of: url) }
        measuring[key] = task
        let value = await task.value
        measuring[key] = nil
        if let value {
            values?[key] = value
            save()
        } else {
            failed.insert(key)
        }
    }

    /// Measures every song on the device that has no ReplayGain tags, one at a time, starting with the
    /// album `first`. Calls `onChange` once that album is done and again at the end.
    func measureAll(in library: LocalMusicLibrary, first: String?, onChange: @escaping () -> Void) {
        sweep?.cancel()
        // It takes a while in a large library, so it waits until the battery isn't being spared.
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return stop() }
        sweep = Task {
            await load()
            let tracks = library.index.tracks, known = values ?? [:], failed = failed
            let (kept, waiting) = await Task.detached(priority: .utility) {
                let keys = Set(tracks.map(Self.key))
                let waiting = tracks.filter { track in
                    let key = Self.key(track)
                    return known[key] == nil && !failed.contains(key)
                        && track.metadata.map { ReplayGain($0).isEmpty } ?? true
                }
                return (keys, waiting.filter { $0.song.albumId == first } + waiting.filter { $0.song.albumId != first })
            }.value
            guard !Task.isCancelled else { return }
            if known.keys.contains(where: { !kept.contains($0) }) {
                values = values?.filter { kept.contains($0.key) }
                save()
            }
            for (index, track) in waiting.enumerated() {
                if index > 0, track.song.albumId != first, waiting[index - 1].song.albumId == first { onChange() }
                progress = (index, waiting.count)
                if let url = await library.localURL(track.id), !Task.isCancelled {
                    await measure(track, url: url, priority: .utility)
                }
                guard !Task.isCancelled else { return }
            }
            progress = nil
            if !waiting.isEmpty { onChange() }
        }
    }

    func stop() {
        sweep?.cancel()
        progress = nil
    }

    private func load() async {
        guard values == nil else { return }
        let saved = await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: LibraryLocations.loudness))
                .flatMap { try? JSONDecoder().decode([String: Loudness].self, from: $0) } ?? [:]
        }.value
        // Another caller may have finished, and measured something, meanwhile.
        if values == nil { values = saved }
    }

    /// Writes the measurements off the main thread, at most every few seconds.
    private func save() {
        unsaved = true
        guard saving == nil else { return }
        saving = Task {
            while unsaved {
                try? await Task.sleep(for: .seconds(5))
                unsaved = false
                let values = values
                await Task.detached(priority: .utility) {
                    try? JSONEncoder().encode(values).write(to: LibraryLocations.loudness, options: .atomic)
                }.value
            }
            saving = nil
        }
    }

    /// Twenty passages of three seconds, spread evenly, come close to measuring the whole song and take a
    /// fraction of the time. Shorter songs are measured whole.
    private nonisolated static func loudness(of url: URL) throws -> Loudness? {
        let file = try AVAudioFile(forReading: url), format = file.processingFormat
        let passage = AVAudioFramePosition(3 * format.sampleRate), count: AVAudioFramePosition = 20
        guard passage > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(passage))
        else { return nil }
        var meter = LoudnessMeter(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        let short = file.length <= passage * count
        for index in 0..<count {
            if !short {
                file.framePosition = (file.length - passage) * (2 * index + 1) / (2 * count)
                meter.skip()
            }
            guard file.framePosition < file.length else { break }
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            meter.add(
                (0..<Int(format.channelCount)).map { UnsafePointer(channels[$0]) }, count: Int(buffer.frameLength))
        }
        guard var result = meter.result else { return nil }
        result.seconds = Double(file.length) / format.sampleRate
        return result
    }
}
