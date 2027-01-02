import Foundation

/// What one folder inside a linked folder holds, worked out from the songs' paths: the folders
/// directly inside it and the songs directly in it, each sorted the way Files sorts names.
public struct FolderListing: Equatable, Sendable {
    public struct Subfolder: Identifiable, Equatable, Sendable {
        public let name: String
        /// The folder's path inside the linked folder, such as "Rock/Queen".
        public let path: String
        /// Songs in it and in the folders inside it, in the order they're listed.
        public let songIDs: [String]
        public var id: String { path }
    }

    public let subfolders: [Subfolder]
    /// Songs directly in this folder, sorted by file name.
    public let songIDs: [String]
    /// Every song in this folder and the ones inside it, folder by folder in the order they're listed.
    public let allSongIDs: [String]
    public var isEmpty: Bool { subfolders.isEmpty && songIDs.isEmpty }

    /// Lists the folder at `path` ("" for the linked folder itself) from `files`: song IDs with
    /// their paths inside the linked folder.
    public init(files: [(id: String, path: String)], at path: String) {
        let prefix = path.isEmpty ? "" : path + "/"
        var here: [(id: String, name: String)] = []
        var inside: [String: [(id: String, path: String)]] = [:]
        for file in files where file.path.hasPrefix(prefix) {
            let rest = file.path.dropFirst(prefix.count)
            guard !rest.isEmpty else { continue }
            if let slash = rest.firstIndex(of: "/") {
                inside[String(rest[..<slash]), default: []].append(file)
            } else {
                here.append((file.id, String(rest)))
            }
        }
        subfolders = inside.sorted { Self.ordered($0.key, $1.key) }.map { name, files in
            let path = prefix + name
            return Subfolder(name: name, path: path, songIDs: FolderListing(files: files, at: path).allSongIDs)
        }
        songIDs = here.sorted { Self.ordered($0.name, $1.name) }.map(\.id)
        allSongIDs = subfolders.flatMap(\.songIDs) + songIDs
    }

    /// Orders names as Files does, so "Track 2" comes before "Track 10".
    static func ordered(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }
}
