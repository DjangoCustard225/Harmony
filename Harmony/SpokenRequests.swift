import HarmonyCore
import SwiftUI

/// What Siri asks of the library, whichever of its frameworks the request comes through.
extension AppStore {
    enum QueuePlace { case now, next, last }

    enum PlayOutcome {
        case playing
        /// Nothing in it is on the device yet.
        case notDownloaded
        case failed
    }

    /// Whether the library is there to search. Siri can start Harmony just for a request, without its window.
    private func prepareForRequest() async {
        Task { await launch() }
        await waitUntilLoaded()
    }

    func matches(for request: MusicRequest) async -> [MusicMatch] {
        await prepareForRequest()
        let finder = musicFinder
        return await Task.detached(priority: .userInitiated) { await finder.value.matches(for: request) }.value
    }

    func matches(for phrase: String) async -> [MusicMatch] {
        await prepareForRequest()
        let finder = musicFinder
        return await Task.detached(priority: .userInitiated) { await finder.value.matches(for: phrase) }.value
    }

    /// Finds a match again by its ID.
    func match(_ id: String) async -> MusicMatch? {
        await prepareForRequest()
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count > 1 ? parts[1] : "") {
        case ("song", let id): return songs(withIDs: [id]).first.map(MusicMatch.song)
        case ("album", let id): return album(id).map(MusicMatch.album)
        case ("artist", let id): return artist(id).map(MusicMatch.artist)
        case ("playlist", let id): return playlist(id).map(MusicMatch.playlist)
        case ("genre", let name): return genres.first { $0.name == name }.map(MusicMatch.genre)
        case ("favorites", _): return .favorites
        case ("everything", _): return .everything
        case ("anything", _): return .anything
        default: return nil
        }
    }

    func songs(in match: MusicMatch) -> [Song] {
        switch match {
        case .song(let song): [song]
        case .album(let album): album.songs
        case .artist(let artist): songs(by: artist)
        case .playlist(let playlist): songs(in: playlist)
        case .genre(let genre): genre.albumIDs.compactMap { album($0) }.flatMap(\.songs)
        case .favorites: favoriteSongs
        case .everything, .anything: songs
        }
    }

    /// Plays or queues a match and returns once it plays, or won't.
    func play(
        _ match: MusicMatch, shuffled: Bool = false, repeating: RepeatMode? = nil, at place: QueuePlace = .now
    ) async -> PlayOutcome {
        await prepareForRequest()
        let songs = songs(in: match)
        if place != .now, player.current != nil {
            guard songs.contains(where: { isDownloaded($0.id) }) else { return .notDownloaded }
            if place == .next { player.playNext(songs) } else { player.addToQueue(songs) }
            return .playing
        }
        if case .anything = match, player.current != nil, !shuffled {
            player.resume()
        } else {
            guard songs.contains(where: { isDownloaded($0.id) }) else { return .notDownloaded }
            switch match {
            case .song(let song):
                // Music carries on with the rest of the album.
                let album = album(song.albumId)?.songs ?? []
                if !shuffled, repeating != .all, let index = album.firstIndex(where: { $0.id == song.id }) {
                    player.play(album, at: index)
                } else {
                    player.play(songs)
                }
            case .album, .playlist, .favorites: if shuffled { player.shuffle(songs) } else { player.play(songs) }
            // An artist or genre has no order of its own.
            case .artist, .genre, .everything, .anything: player.shuffle(songs)
            }
        }
        if let repeating { player.setRepeat(repeating) }
        return await waitForPlayback()
    }

    /// Siri gives a request about ten seconds, and may suspend Harmony after that unless music plays.
    private func waitForPlayback() async -> PlayOutcome {
        for _ in 0..<70 {
            if player.isPlaying { return .playing }
            if player.error != nil { return .failed }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // A song that's slow to open still starts.
        return player.isOpening ? .playing : .failed
    }

    /// Stars or unstars a match. Things that aren't in Favorites themselves can't be.
    func setFavorite(_ match: MusicMatch, _ favorite: Bool) -> Bool {
        let (id, kind): (String, Favorites.Kind)
        switch match {
        case .song(let song): (id, kind) = (song.id, .song)
        case .album(let album): (id, kind) = (album.id, .album)
        case .artist(let artist): (id, kind) = (artist.id, .artist)
        case .playlist(let playlist): (id, kind) = (playlist.id, .playlist)
        case .genre, .favorites, .everything, .anything: return false
        }
        if isFavorite(id, as: kind) != favorite { toggleFavorite(id, as: kind) }
        return true
    }
}
