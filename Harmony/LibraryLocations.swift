import Foundation

extension URL {
    /// A file inside this folder. `appendingPathComponent` asks the disk each time whether it's a folder,
    /// which adds up over a library's worth of songs and covers.
    func file(_ path: String) -> URL { appending(path: path, directoryHint: .notDirectory) }

    /// Removes the files of these types in this folder that aren't in `kept`. New ones stay, since what they're for
    /// may only be known in a moment.
    func removeFiles(ofType types: Set<String>, except kept: Set<String>) {
        let files = FileManager.default, old = Date().addingTimeInterval(-3600)
        let found = try? files.contentsOfDirectory(at: self, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in found ?? [] where types.contains(file.pathExtension) && !kept.contains(file.lastPathComponent) {
            guard !Task.isCancelled else { return }
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, changed < old { try? files.removeItem(at: file) }
        }
    }
}

/// Where Harmony keeps its files. The Files app shows the Documents folder, so it holds only music;
/// the library's index, playlists, favorites and saved covers live in Application Support instead.
///
/// Each path is worked out once: asking iOS for a folder takes a while, and every cover needs one.
enum LibraryLocations {
    /// Imported songs, shown in Files as Harmony › Music.
    static let music = URL.documentsDirectory.appendingPathComponent("Music", isDirectory: true)
    private static let data = URL.applicationSupportDirectory.appendingPathComponent("Library", isDirectory: true)
    static let index = data.file("Library.json")
    static let playlists = data.file("Playlists.json")
    static let favorites = data.file("Favorites.json")
    /// The queue when Harmony was last used, which comes back at the next launch.
    static let queue = data.file("Queue.json")
    /// How loud each song is, for ReplayGain.
    static let loudness = data.file("Loudness.json")
    /// Covers saved from songs' tags, one file per song.
    static let artwork = data.appendingPathComponent("Artwork", isDirectory: true)

    /// False after the device restarts until it's first unlocked, when iOS may already start Harmony.
    static var areReadable: Bool {
        [index, playlists, favorites].allSatisfy {
            !FileManager.default.fileExists(atPath: $0.path) || (try? FileHandle(forReadingFrom: $0)) != nil
        }
    }

    /// A saved file's contents, or nil when there's none yet.
    static func read<Value: Decodable>(_ file: URL) throws -> Value? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
    }

    /// Moves the index, playlists and favorites that earlier versions kept beside the music. It's
    /// a few renames, so it runs at launch before any of them is read.
    static func moveSavedData() throws {
        let files = FileManager.default
        try files.createDirectory(at: music, withIntermediateDirectories: true)
        try files.createDirectory(at: artwork, withIntermediateDirectories: true)
        for destination in [index, playlists, favorites] {
            move(music.appendingPathComponent(destination.lastPathComponent), to: destination)
        }
        removeEmptyInbox()
    }

    /// Files opened in Harmony from other apps arrive in Documents/Inbox, which Files would show
    /// beside the music. Each is removed once imported, so an empty Inbox is removed too.
    static func removeEmptyInbox() {
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        guard (try? FileManager.default.contentsOfDirectory(atPath: inbox.path))?.isEmpty == true else { return }
        try? FileManager.default.removeItem(at: inbox)
    }

    /// Moves covers that earlier versions saved beside the music. A large library has thousands,
    /// so this runs off the main thread, before the library is opened.
    static func moveSavedArtwork() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: music.path)) ?? []
        for name in names where name.hasSuffix(".artwork") {
            move(music.appendingPathComponent(name), to: artwork.appendingPathComponent(name))
        }
    }

    /// A copy already at `destination` was written by this version, so it's the one kept.
    private static func move(_ source: URL, to destination: URL) {
        let files = FileManager.default
        guard files.fileExists(atPath: source.path) else { return }
        if files.fileExists(atPath: destination.path) {
            try? files.removeItem(at: source)
        } else {
            try? files.moveItem(at: source, to: destination)
        }
    }
}
