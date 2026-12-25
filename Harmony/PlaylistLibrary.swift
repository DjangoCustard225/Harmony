import Foundation
import HarmonyCore

/// Playlists, saved in Playlists.json next to the music library's own index (see `LibraryLocations`).
@MainActor
final class PlaylistLibrary {
    private(set) var collection: PlaylistCollection
    /// Set when an existing file couldn't be read. It is left in place until the user changes a playlist.
    private(set) var loadError: Error?
    private let writer = FileWriter(LibraryLocations.playlists)

    init(_ saved: Result<PlaylistCollection?, Error>) {
        switch saved {
        case .success(let value): collection = value ?? PlaylistCollection()
        case .failure(let error):
            collection = PlaylistCollection()
            loadError = error
        }
    }

    /// Applies a change and saves it in the background. If that fails the change stays in memory, and the
    /// next save writes it too.
    @discardableResult
    func update<Result>(
        _ change: (inout PlaylistCollection) -> Result, onFailure: @escaping @MainActor (Error) -> Void
    ) -> Result {
        let result = change(&collection)
        loadError = nil
        writer.write(priority: .userInitiated, { self.collection }, onFailure: onFailure)
        return result
    }

    func waitForWrites() async { await writer.finish() }
}
