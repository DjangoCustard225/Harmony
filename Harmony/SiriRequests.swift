import HarmonyCore
import Intents

/// Plays, adds and stars what someone asks Siri for, in the car above all: "Play Parachutes in Harmony", "Add this
/// to my Road Trip playlist" or "I like this song". CarPlay's Ask Siri row works through this.
/// `SiriActions` does the same for the Siri of iOS 27, which looks things up in another way.
final class SiriRequestHandler: NSObject, INPlayMediaIntentHandling, INAddMediaIntentHandling,
    INUpdateMediaAffinityIntentHandling
{
    @MainActor private static var store: AppStore { .shared }

    // MARK: Play

    func resolveMediaItems(for intent: INPlayMediaIntent) async -> [INPlayMediaMediaItemResolutionResult] {
        guard let match = await Self.match(intent.mediaSearch) else { return [.unsupported()] }
        return INPlayMediaMediaItemResolutionResult.successes(with: [match.mediaItem])
    }

    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        var match: MusicMatch? = .anything
        if let item = intent.mediaItems?.first ?? intent.mediaContainer {
            match = await Self.match(item)
        } else if intent.resumePlayback != true {
            match = await Self.match(intent.mediaSearch)
        }
        guard let match else { return INPlayMediaIntentResponse(code: .failure, userActivity: nil) }
        let repeating: RepeatMode? =
            switch intent.playbackRepeatMode {
            case .none: .off
            case .one: .one
            case .all: .all
            default: nil
            }
        let place: AppStore.QueuePlace =
            switch intent.playbackQueueLocation {
            case .next: .next
            case .later: .last
            default: .now
            }
        let outcome = await Self.store.play(
            match, shuffled: intent.playShuffled ?? false, repeating: repeating, at: place)
        return INPlayMediaIntentResponse(code: outcome == .playing ? .success : .failure, userActivity: nil)
    }

    // MARK: Add to a playlist

    func resolveMediaItems(for intent: INAddMediaIntent) async -> [INAddMediaMediaItemResolutionResult] {
        guard let match = await Self.match(intent.mediaSearch, orPlaying: true) else { return [.unsupported()] }
        return INAddMediaMediaItemResolutionResult.successes(with: [match.mediaItem])
    }

    func resolveMediaDestination(for intent: INAddMediaIntent) async -> INAddMediaMediaDestinationResolutionResult {
        guard let destination = intent.mediaDestination else { return .needsValue() }
        guard case .playlist(let name) = destination else { return .success(with: destination) }
        guard let playlist = await Self.playlist(name) else {
            return .unsupported(forReason: .playlistNameNotFound)
        }
        return .success(with: .playlist(playlist.name))
    }

    func handle(intent: INAddMediaIntent) async -> INAddMediaIntentResponse {
        guard let item = intent.mediaItems?.first, let match = await Self.match(item) else {
            return INAddMediaIntentResponse(code: .failure, userActivity: nil)
        }
        // Everything Siri finds is in the library already.
        if case .playlist(let name) = intent.mediaDestination {
            guard let playlist = await Self.playlist(name) else {
                return INAddMediaIntentResponse(code: .failure, userActivity: nil)
            }
            await MainActor.run { Self.store.addToPlaylist(Self.store.songs(in: match), playlist) }
        }
        return INAddMediaIntentResponse(code: .success, userActivity: nil)
    }

    // MARK: Like

    func resolveMediaItems(for intent: INUpdateMediaAffinityIntent) async
        -> [INUpdateMediaAffinityMediaItemResolutionResult]
    {
        guard let match = await Self.match(intent.mediaSearch, orPlaying: true) else { return [.unsupported()] }
        return INUpdateMediaAffinityMediaItemResolutionResult.successes(with: [match.mediaItem])
    }

    func handle(intent: INUpdateMediaAffinityIntent) async -> INUpdateMediaAffinityIntentResponse {
        guard let item = intent.mediaItems?.first, let match = await Self.match(item) else {
            return INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil)
        }
        let done = await Self.store.setFavorite(match, intent.affinityType == .like)
        return INUpdateMediaAffinityIntentResponse(code: done ? .success : .failure, userActivity: nil)
    }

    // MARK: Looking things up

    private static func match(_ item: INMediaItem) async -> MusicMatch? {
        guard let id = item.identifier else { return nil }
        return await store.match(id)
    }

    private static func playlist(_ name: String?) async -> Playlist? {
        for match in await store.matches(for: MusicRequest(kind: .playlist, name: name)) {
            if case .playlist(let playlist) = match { return playlist }
        }
        return nil
    }

    /// `orPlaying` makes a request that names nothing mean the playing song.
    private static func match(_ search: INMediaSearch?, orPlaying: Bool = false) async -> MusicMatch? {
        let request = MusicRequest(search)
        if search?.reference == .currentlyPlaying || orPlaying && request == MusicRequest(kind: request.kind) {
            return await playing(request.kind)
        }
        if let match = await store.matches(for: request).first { return match }
        // Siri sometimes passes on what it heard in one piece.
        guard let name = search?.mediaName, search?.artistName == nil else { return nil }
        return await store.matches(for: name).first
    }

    @MainActor private static func playing(_ kind: MusicRequest.Kind) -> MusicMatch? {
        guard let song = store.player.current else { return nil }
        switch kind {
        case .album: return store.album(song.albumId).map(MusicMatch.album)
        case .artist: return store.artistPage(for: song).map(MusicMatch.artist)
        default: return .song(song)
        }
    }
}

extension MusicRequest {
    fileprivate init(_ search: INMediaSearch?) {
        let kind: Kind =
            switch search?.mediaType {
            case .song: .song
            case .album: .album
            case .artist: .artist
            case .genre: .genre
            case .playlist: .playlist
            default: .any
            }
        self.init(
            kind: kind, name: search?.mediaName ?? search?.moodNames?.first, artist: search?.artistName,
            album: search?.albumName, genre: search?.genreNames?.first)
    }
}

extension MusicMatch {
    var mediaItem: INMediaItem {
        let type: INMediaItemType =
            switch self {
            case .song: .song
            case .album: .album
            case .artist: .artist
            case .playlist, .favorites: .playlist
            case .genre: .genre
            case .everything, .anything: .music
            }
        return INMediaItem(identifier: id, title: title, type: type, artwork: nil, artist: artistName)
    }
}
