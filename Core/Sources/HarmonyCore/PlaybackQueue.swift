import Foundation

public enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off, all, one

    /// What the repeat button turns on next.
    public var next: Self {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

public struct PlaybackQueue: Sendable {
    public private(set) var songs: [Song] = []
    public private(set) var index: Int = 0
    public var repeatMode: RepeatMode = .off
    public private(set) var shuffled = false
    private var original: [Song] = []
    public var current: Song? { songs.indices.contains(index) ? songs[index] : nil }
    public init() {}
    public mutating func replace(_ songs: [Song], startingAt index: Int = 0, shuffle: Bool = false) {
        original = songs
        self.songs = songs
        self.index = max(0, min(index, songs.count - 1))
        shuffled = shuffle
        if shuffle, let current {
            self.songs = [current] + songs.enumerated().filter { $0.offset != self.index }.map(\.element).shuffled()
            self.index = 0
        }
    }
    public mutating func refreshMetadata(_ updated: [Song]) {
        let byID = updated.reduce(into: [String: Song]()) { $0[$1.id] = $1 }
        songs = songs.map { byID[$0.id] ?? $0 }
        original = original.map { byID[$0.id] ?? $0 }
    }
    public mutating func advance(automatic: Bool = false) -> Bool {
        guard !songs.isEmpty else { return false }
        if automatic && repeatMode == .one { return true }
        if index + 1 < songs.count {
            index += 1
            return true
        }
        if repeatMode == .all {
            index = 0
            return true
        }
        return false
    }
    /// Steps back one song, wrapping to the last with repeat-all. Returns whether the song changed.
    @discardableResult
    public mutating func previous() -> Bool {
        if index > 0 {
            index -= 1
            return true
        }
        guard repeatMode == .all, songs.count > 1 else { return false }
        index = songs.count - 1
        return true
    }
    public mutating func select(_ index: Int) { if songs.indices.contains(index) { self.index = index } }
    /// The songs after the current one.
    public var upcoming: ArraySlice<Song> { songs.isEmpty ? [] : songs[(index + 1)...] }
    /// Adds songs after the current one (`next`) or at the end, in the given order.
    public mutating func append(_ added: [Song], next: Bool) {
        guard !added.isEmpty else { return }
        let playing = current
        songs.insert(contentsOf: added, at: next && !songs.isEmpty ? index + 1 : songs.count)
        // Keep the unshuffled order in step so "Play next" survives toggling shuffle.
        if !shuffled {
            original = songs
        } else if next, let playing, let position = original.firstIndex(where: { $0.id == playing.id }) {
            original.insert(contentsOf: added, at: position + 1)
        } else {
            original.append(contentsOf: added)
        }
    }
    /// Removes songs after the current one; `offsets` are positions in `songs`. Earlier songs and the
    /// current one stay, and the unshuffled order loses the same songs.
    public mutating func removeUpcoming(at offsets: IndexSet) {
        let valid = offsets.filter { $0 > index && songs.indices.contains($0) }
        guard !valid.isEmpty else { return }
        var removed: [String: Int] = [:]
        for offset in valid { removed[songs[offset].id, default: 0] += 1 }
        for offset in valid.sorted(by: >) { songs.remove(at: offset) }
        guard shuffled else {
            original = songs
            return
        }
        // Drop the same number of each song from the unshuffled order, never the one playing.
        let playing = current?.id
        var keptPlaying = false
        original = original.filter { song in
            if song.id == playing, !keptPlaying {
                keptPlaying = true
                return true
            }
            guard let count = removed[song.id], count > 0 else { return true }
            removed[song.id] = count - 1
            return false
        }
    }
    /// Moves a song that's still to come to another place after the current one. Both are positions in
    /// `songs`, the second being where the song ends up. While shuffled, the unshuffled order stays.
    public mutating func moveUpcoming(from source: Int, to destination: Int) {
        guard source > index, destination > index, source != destination, songs.indices.contains(source),
            songs.indices.contains(destination)
        else { return }
        songs.insert(songs.remove(at: source), at: destination)
        if !shuffled { original = songs }
    }
    /// The queue as song IDs, for saving between launches.
    public struct Saved: Codable, Equatable, Sendable {
        public var songIDs: [String]
        public var originalIDs: [String]
        public var index: Int
        public var repeatMode: RepeatMode
        public var shuffled: Bool
    }

    public var saved: Saved {
        Saved(
            songIDs: songs.map(\.id), originalIDs: original.map(\.id), index: index, repeatMode: repeatMode,
            shuffled: shuffled)
    }

    /// Rebuilds a saved queue from the songs still in the library. A current song that's gone
    /// gives way to the next one left; nil when none of the songs are left.
    public init?(_ saved: Saved, song: (String) -> Song?) {
        var songs: [Song] = []
        var index: Int?
        for (offset, id) in saved.songIDs.enumerated() {
            guard let found = song(id) else { continue }
            if index == nil, offset >= saved.index { index = songs.count }
            songs.append(found)
        }
        guard !songs.isEmpty else { return nil }
        self.songs = songs
        self.index = index ?? songs.count - 1
        original = saved.originalIDs.compactMap(song)
        repeatMode = saved.repeatMode
        shuffled = saved.shuffled
    }

    public mutating func clearUpcoming() {
        guard songs.indices.contains(index) else { return }
        removeUpcoming(at: IndexSet((index + 1)..<songs.count))
    }
    public enum Removal: Equatable, Sendable {
        /// The current song is unaffected.
        case unchanged
        /// The current song was swapped for its replacement (for example a kept duplicate copy).
        case replaced
        /// The current song was removed and the following song is now current.
        case advanced
        /// Nothing is left to play after the current song.
        case ended
    }

    /// Removes songs, or swaps in their replacements, keeping the current position in the queue.
    /// When the current song is removed, the next remaining song becomes current, wrapping with repeat-all.
    public mutating func remove(_ ids: Set<String>, replacements: [String: Song] = [:]) -> Removal {
        guard let playing = current else { return .unchanged }
        func survives(_ song: Song) -> Bool { replacements[song.id] != nil || !ids.contains(song.id) }
        func filtered(_ list: [Song]) -> [Song] {
            list.compactMap { song in replacements[song.id] ?? (ids.contains(song.id) ? nil : song) }
        }
        // Songs before the current one that remain; this is the current song's new position.
        let before = songs[..<index].filter(survives).count
        songs = filtered(songs)
        original = filtered(original)
        if let replacement = replacements[playing.id] {
            index = before
            return replacement.id == playing.id ? .unchanged : .replaced
        }
        if !ids.contains(playing.id) {
            index = before
            return .unchanged
        }
        if before < songs.count {
            index = before
            return .advanced
        }
        if repeatMode == .all, !songs.isEmpty {
            index = 0
            return .advanced
        }
        index = max(0, songs.count - 1)
        return .ended
    }

    public mutating func toggleShuffle() {
        guard let current else { return }
        if shuffled {
            songs = original
            index = songs.firstIndex(where: { $0.id == current.id }) ?? 0
        } else {
            songs = [current] + songs.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            index = 0
        }
        shuffled.toggle()
    }
}
