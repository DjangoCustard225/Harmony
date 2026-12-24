import Foundation

public enum ReplayGainMode: String, CaseIterable, Identifiable, Sendable {
    case off, song, album
    public var id: Self { self }
    public var title: String {
        switch self {
        case .off: "Off"
        case .song: "Song"
        case .album: "Album"
        }
    }
}

/// How much louder or quieter a song should play to match others, from its ReplayGain tags or `Loudness`.
public struct ReplayGain: Equatable, Sendable {
    /// Decibels to add.
    public var song: Double?
    public var album: Double?
    /// The loudest sample, where 1 is full scale.
    public var songPeak: Double?
    public var albumPeak: Double?

    public static let tags = [
        "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_PEAK",
    ]

    public init(song: Double? = nil, album: Double? = nil, songPeak: Double? = nil, albumPeak: Double? = nil) {
        self.song = song
        self.album = album
        self.songPeak = songPeak
        self.albumPeak = albumPeak
    }

    public init(_ metadata: TrackMetadata) {
        self.init(
            song: Self.decibels(metadata.values(Self.tags[0]).first),
            album: Self.decibels(metadata.values(Self.tags[1]).first),
            songPeak: Self.peak(metadata.values(Self.tags[2]).first),
            albumPeak: Self.peak(metadata.values(Self.tags[3]).first))
    }

    public var isEmpty: Bool { song == nil && album == nil }

    /// The ReplayGain tag a format's own name for it stands for, such as iTunes's
    /// "com.apple.iTunes.replaygain_track_gain".
    public static func tag(named name: String) -> String? {
        let name = name.uppercased()
        return tags.first { name.hasSuffix($0) }
    }

    /// What to multiply samples by. Falls back to the other gain when a song has only one, and
    /// never raises a song so far that its known peak would clip.
    public func scale(for mode: ReplayGainMode) -> Float {
        let choice: (gain: Double?, peak: Double?)
        switch mode {
        case .off: return 1
        case .song: choice = song != nil ? (song, songPeak) : (album, albumPeak)
        case .album: choice = album != nil ? (album, albumPeak) : (song, songPeak)
        }
        guard let gain = choice.gain else { return 1 }
        let scale = pow(10, gain / 20)
        guard scale > 1, let peak = choice.peak else { return Float(scale) }
        return Float(max(1, min(scale, 1 / peak)))
    }

    /// Reads "-7.43 dB". Values no tagger would write are ignored, so a bad tag can't blast a song.
    private static func decibels(_ text: String?) -> Double? {
        number(text).flatMap { abs($0) <= 40 ? min($0, 20) : nil }
    }
    private static func peak(_ text: String?) -> Double? { number(text).flatMap { $0 > 0 && $0 < 100 ? $0 : nil } }
    private static func number(_ text: String?) -> Double? {
        guard let first = text?.split(whereSeparator: \.isWhitespace).first else { return nil }
        var digits = first.replacingOccurrences(of: ",", with: ".")
        if digits.lowercased().hasSuffix("db") { digits.removeLast(2) }
        return Double(digits).flatMap { $0.isFinite ? $0 : nil }
    }
}
