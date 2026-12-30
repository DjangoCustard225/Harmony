import Combine
import CryptoKit
import HarmonyCore
import Observation
import UIKit
import WidgetKit

/// Keeps the widgets in step with the player and the library: writes what they show, with small
/// copies of the covers, into the shared folder.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()
    private var store: AppStore { .shared }
    private var published: WidgetContent?
    private var scheduled: Task<Void, Never>?
    /// The latest write; each one waits for the one before.
    private var writing: Task<Void, Never>?
    private var queueChanges: AnyCancellable?
    /// What covers are called in the shared folder, by song. Refreshing tags can replace a cover, which
    /// starts a new session.
    private var coverNames: [String: String] = [:]
    private var coverSession: UUID?

    func start() {
        guard queueChanges == nil, SharedContainer.widgets != nil else { return }
        store.player.onNowPlayingChange = { [weak self] in self?.schedule() }
        queueChanges = store.player.$queue.sink { [weak self] _ in self?.schedule() }
        PlaybackCommand.run = { [weak self] in await self?.perform($0) }
        observeLibrary()
    }

    private func observeLibrary() {
        withObservationTracking {
            _ = (store.recentAlbums, store.favorites, store.playlists, store.isLibraryLoaded)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.schedule()
                self?.observeLibrary()
            }
        }
    }

    /// Publishes shortly, so a burst of changes is written once.
    private func schedule() {
        scheduled?.cancel()
        scheduled = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await publish()
        }
    }

    /// A widget's button. The widget redraws as soon as this returns, so it waits for the change.
    private func perform(_ command: PlaybackCommand) async {
        // Without a window, nothing else opens the linked folders the song may be in.
        Task { await store.launch() }
        await store.waitUntilLoaded()
        let player = store.player
        switch command {
        case .toggle: player.toggle()
        case .next: player.next()
        case .previous: player.previous()
        }
        for _ in 0..<50 where player.isOpening { try? await Task.sleep(for: .milliseconds(100)) }
        await publish()
    }

    private func publish() async {
        let previous = writing
        let task = Task {
            await previous?.value
            await write()
        }
        writing = task
        await task.value
    }

    private func write() async {
        // Publishing before the library is read would empty the widgets.
        guard store.isLibraryLoaded, let folder = SharedContainer.widgets else { return }
        var covers: [String: @MainActor () async -> UIImage?] = [:]
        let content = content(covers: &covers)
        let old: WidgetContent
        if let published {
            old = published
        } else {
            old = await Task.detached { WidgetContent.load(from: folder) }.value
        }
        let playerChanged = !old.playerLooksLike(content)
        let recentChanged = old.recent != content.recent, favoritesChanged = old.favorites != content.favorites
        guard playerChanged || recentChanged || favoritesChanged else {
            // What the widgets show stays the measure, or a position drifting a little each time would go unnoticed.
            published = old
            return
        }
        let names = Array(covers.keys)
        let missing = await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return names.filter { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        }.value
        for name in missing {
            guard let image = await covers[name]?() else { continue }
            await Task.detached(priority: .utility) {
                try? image.jpegData(compressionQuality: 0.85)?
                    .write(to: folder.appendingPathComponent(name), options: .atomic)
            }.value
        }
        let saved = await Task.detached(priority: .utility) { () -> Bool in
            guard (try? content.save(to: folder)) != nil else { return false }
            let keep = content.covers.union([WidgetContent.fileName])
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where !keep.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            return true
        }.value
        guard saved else { return }
        published = content
        if playerChanged { WidgetCenter.shared.reloadTimelines(ofKind: "NowPlaying") }
        if recentChanged { WidgetCenter.shared.reloadTimelines(ofKind: "RecentlyAdded") }
        if favoritesChanged { WidgetCenter.shared.reloadTimelines(ofKind: "Favorites") }
    }

    private func content(covers: inout [String: @MainActor () async -> UIImage?]) -> WidgetContent {
        let player = store.player, artwork = store.artwork, profiles = store.artistProfiles
        if coverSession != store.sessionID {
            coverSession = store.sessionID
            coverNames = [:]
        }

        func cover(_ id: String?) -> String? {
            guard let id, let library = store.library, let file = library.artworkURL(id) else { return nil }
            let name: String
            if let known = coverNames[id] {
                name = known
            } else {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate
                name = "\(id)-\(Int(modified?.timeIntervalSince1970 ?? 0)).jpg"
                coverNames[id] = name
            }
            covers[name] = { await artwork.image(id: id, library: library, size: 480) }
            return name
        }
        func photo(_ artist: Artist) -> String? {
            guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false,
                let profile = profiles.cached(artist), let url = profile.photoURL
            else { return cover(artist.coverArt) }
            let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined() + ".jpg"
            covers[name] = { await profiles.photo(profile, size: 480) }
            return name
        }
        func item(_ album: Album) -> WidgetContent.Item {
            .init(title: album.name, subtitle: album.artistName, cover: cover(album.coverArt), link: .album(album.id))
        }

        let nowPlaying = player.current.map { song in
            WidgetContent.NowPlaying(
                title: song.title, artist: song.artistName, album: song.album, cover: cover(song.coverArt),
                duration: player.duration, elapsed: player.position, date: Date(), isPlaying: player.isPlaying)
        }
        let shown = 12
        let playlists = store.favoritePlaylists.prefix(shown).map { playlist in
            let songs = store.songs(in: playlist)
            return WidgetContent.Item(
                title: playlist.name, subtitle: counted(songs.count, "song"),
                cover: cover(songs.last { $0.coverArt != nil }?.coverArt), link: .playlist(playlist.id))
        }
        let artists = store.favoriteArtists.prefix(shown).map {
            WidgetContent.Item(title: $0.name, subtitle: "Artist", cover: photo($0), link: .artist($0.id))
        }
        return WidgetContent(
            nowPlaying: nowPlaying,
            upNext: player.queue.upcoming.prefix(4).map {
                .init(title: $0.title, subtitle: $0.artistName, cover: cover($0.coverArt))
            },
            recent: store.recentAlbums.prefix(shown).map(item),
            favorites: Array((store.favoriteAlbums.prefix(shown).map(item) + playlists + artists).prefix(shown)))
    }
}
