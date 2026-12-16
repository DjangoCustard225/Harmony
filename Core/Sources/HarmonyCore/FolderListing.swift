import Foundation

/// What one folder inside a linked folder holds, worked out from the songs' paths: the folders
/// directly inside it and the songs directly in it, each sorted the way Files sorts names.
public struct FolderListing: Equatable, Sendable {
    public struct Subfolder: Identifiable, Equatable, Sendable {
        public let name: String
        /// The folder's path inside the linked folder, such as "Rock/Queen".
        public let path: String
        /// Songs in it and in the folders inside it.
        public let songCount: Int
        public var id: String { path }
    }

    public let subfolders: [Subfolder]
    /// Songs directly in this folder, sorted by file name.
    public let songIDs: [String]
    /// Songs in this folder and everything inside it, in the order they're listed: each folder's
    /// own songs, then the folders inside it, one after another.
    public let allSongIDs: [String]

    /// Lists the folder at `path` ("" for the linked folder itself) from `files`: song IDs with
    /// their paths inside the linked folder.
    public init(files: [(id: String, path: String)], at path: String) {
        let prefix = path.isEmpty ? "" : path + "/"
        var here: [(id: String, name: String)] = []
        var counts: [String: Int] = [:]
        var all: [(id: String, path: String)] = []
        for file in files where file.path.hasPrefix(prefix) {
            let rest = file.path.dropFirst(prefix.count)
            guard !rest.isEmpty else { continue }
            all.append(file)
            if let slash = rest.firstIndex(of: "/") {
                counts[String(rest[..<slash]), default: 0] += 1
            } else {
                here.append((file.id, String(rest)))
            }
        }
        subfolders = counts.map { Subfolder(name: $0.key, path: prefix + $0.key, songCount: $0.value) }
            .sorted { Self.ordered($0.name, $1.name) }
        songIDs = here.sorted { Self.ordered($0.name, $1.name) }.map(\.id)
        allSongIDs = all.sorted { Self.listed($0.path, before: $1.path) }.map(\.id)
    }

    /// Whether the song at path `a` is listed before the one at `b`: songs come before folders
    /// at the same level, and names otherwise sort as in Files.
    static func listed(_ a: String, before b: String) -> Bool {
        let first = a.split(separator: "/", omittingEmptySubsequences: false)
        let second = b.split(separator: "/", omittingEmptySubsequences: false)
        for level in 0..<min(first.count, second.count) {
            let aIsFile = level == first.count - 1
            let bIsFile = level == second.count - 1
            if aIsFile != bIsFile { return aIsFile }
            if first[level] != second[level] { return ordered(String(first[level]), String(second[level])) }
        }
        return first.count < second.count
    }

    /// Orders names as Files does, so "Track 2" comes before "Track 10".
    static func ordered(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }
}
