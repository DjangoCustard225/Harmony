import Foundation

/// Where Harmony keeps its files. The Files app shows the Documents folder, so it holds only music;
/// the library's index, playlists, favorites and saved covers live in Application Support instead.
enum LibraryLocations {
    /// Imported songs, shown in Files as Harmony › Music.
    static var music: URL { URL.documentsDirectory.appendingPathComponent("Music", isDirectory: true) }
    private static var data: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Library", isDirectory: true)
    }
    static var index: URL { data.appendingPathComponent("Library.json") }
    static var playlists: URL { data.appendingPathComponent("Playlists.json") }
    static var favorites: URL { data.appendingPathComponent("Favorites.json") }
    /// The queue when Harmony was last used, which comes back at the next launch.
    static var queue: URL { data.appendingPathComponent("Queue.json") }
    /// Covers saved from songs' tags, one file per song.
    static var artwork: URL { data.appendingPathComponent("Artwork", isDirectory: true) }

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
