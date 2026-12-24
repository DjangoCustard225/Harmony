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
    public var isEmpty: Bool { subfolders.isEmpty && songIDs.isEmpty }

    /// Lists the folder at `path` ("" for the linked folder itself) from `files`: song IDs with
    /// their paths inside the linked folder.
    public init(files: [(id: String, path: String)], at path: String) {
        let prefix = path.isEmpty ? "" : path + "/"
        var here: [(id: String, name: String)] = []
        var counts: [String: Int] = [:]
        for file in files where file.path.hasPrefix(prefix) {
            let rest = file.path.dropFirst(prefix.count)
            guard !rest.isEmpty else { continue }
            if let slash = rest.firstIndex(of: "/") {
                counts[String(rest[..<slash]), default: 0] += 1
            } else {
                here.append((file.id, String(rest)))
            }
        }
        subfolders = counts.map { Subfolder(name: $0.key, path: prefix + $0.key, songCount: $0.value) }
            .sorted { Self.ordered($0.name, $1.name) }
        songIDs = here.sorted { Self.ordered($0.name, $1.name) }.map(\.id)
    }

    /// Orders names as Files does, so "Track 2" comes before "Track 10".
    static func ordered(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }
}
