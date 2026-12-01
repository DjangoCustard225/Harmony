import Foundation

/// Which playlist a song in a chosen folder belongs to: the folder it sits in, so a folder of
/// artist or album folders becomes one playlist each. Disc folders ("CD 2") join their album.
public enum FolderPlaylists {
    /// The song's playlist folder, relative to the chosen folder; empty for the folder itself.
    public static func folder(of path: String) -> String {
        var parts = path.split(separator: "/").dropLast()
        if let last = parts.last, isDiscFolder(String(last)) { parts = parts.dropLast() }
        return parts.joined(separator: "/")
    }

    /// The playlist name for a folder from `folder(of:)`.
    public static func name(of folder: String, in rootName: String) -> String {
        folder.split(separator: "/").last.map(String.init) ?? rootName
    }

    /// Paths grouped by playlist folder, each group in name order, groups in name order.
    public static func groups(_ paths: [String]) -> [(folder: String, paths: [String])] {
        let sorted = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var order: [String] = []
        var members: [String: [String]] = [:]
        for path in sorted {
            let folder = folder(of: path)
            if members[folder] == nil { order.append(folder) }
            members[folder, default: []].append(path)
        }
        return order.map { ($0, members[$0] ?? []) }
    }

    static func isDiscFolder(_ name: String) -> Bool {
        let lowered = name.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["disc", "disk", "cd"] where lowered.hasPrefix(prefix) {
            let rest = lowered.dropFirst(prefix.count).trimmingCharacters(
                in: .whitespaces.union(.punctuationCharacters))
            if !rest.isEmpty && rest.allSatisfy(\.isNumber) { return true }
        }
        return false
    }
}
