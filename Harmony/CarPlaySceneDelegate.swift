import CarPlay
import Combine
import HarmonyCore
import MediaPlayer
import Observation

/// The car's screen: the library as lists, and the system's Now Playing screen. It can open without the
/// phone's window, so it uses the shared store. Named in Info.plist's scene manifest.
@objc(CarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var store: AppStore { .shared }
    private var interface: CPInterfaceController?
    private let playlists = CarPlaySceneDelegate.tab("Playlists", "music.note.list")
    private let albums = CarPlaySceneDelegate.tab("Albums", "square.stack")
    private let artists = CarPlaySceneDelegate.tab("Artists", "music.microphone")
    private let songs = CarPlaySceneDelegate.tab("Songs", "music.note")
    private var queueChanges: AnyCancellable?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController
    ) {
        interface = interfaceController
        interfaceController.setRootTemplate(
            CPTabBarTemplate(templates: [playlists, albums, artists, songs]), animated: false, completion: nil)
        configureNowPlaying()
        observeLibrary()
        Task {
            await store.waitUntilLoaded()
            // Without the phone's window nothing else opens linked folders.
            await store.library?.openLinkedFolders()
            #if targetEnvironment(simulator)
                await showDemoPage()
            #endif
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        CPNowPlayingTemplate.shared.remove(self)
        queueChanges = nil
        interface = nil
    }

    #if targetEnvironment(simulator)
        /// For the screenshot workflow, which can open the app on the car screen but not browse it:
        /// indexes the sample songs, then shows each page in turn.
        private func showDemoPage() async {
            guard ProcessInfo.processInfo.environment["HARMONY_DEMO"] != nil,
                let tabs = interface?.rootTemplate as? CPTabBarTemplate
            else { return }
            await store.refreshLibraryFromDisk()
            store.notice = nil
            if store.playlists.isEmpty {
                store.createPlaylist(name: "Road Trip", songs: Array(store.songs.prefix(6)))
            }
            for page in [playlists, albums, artists, songs] {
                tabs.select(page)
                try? await Task.sleep(for: .seconds(12))
            }
            store.player.play(store.songs)
            showNowPlaying()
        }
    #endif

    // MARK: Tabs

    private static func tab(_ title: String, _ symbol: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        return template
    }

    /// Fills the tabs, and again whenever the library or the playlists change.
    private func observeLibrary() {
        guard interface != nil else { return }
        withObservationTracking {
            reload()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLibrary() }
        }
    }

    private func reload() {
        let empty = store.isLibraryLoaded ? "No music yet" : "Loading…"
        for template in [playlists, albums, artists, songs] { template.emptyViewTitleVariants = [empty] }
        playlists.emptyViewTitleVariants = [store.isLibraryLoaded ? "No playlists yet" : "Loading…"]

        show(
            store.playlists.map { playlist in
                let songs = store.songs(in: playlist)
                return row(
                    playlist.name, detail: counted(songs.count, "song"), cover: store.playlistCovers(songs).first,
                    symbol: "music.note.list"
                ) { [weak self] in
                    self?.push(playlist.name, songs: songs)
                }
            }, in: playlists)
        show(store.albums.map(albumRow), in: albums)
        show(
            store.artists.map { artist in
                row(artist.name, symbol: "music.microphone") { [weak self] in self?.push(artist) }
            }, in: artists)
        let all = store.songs
        show(songRows(all), header: all.isEmpty ? [] : [shuffleRow(all)], in: songs)
    }

    // MARK: Rows

    private func row(
        _ title: String, detail: String? = nil, cover: String? = nil, symbol: String,
        action: @escaping @MainActor () -> Void
    ) -> CarPlayRow {
        let item = CPListItem(text: title, detailText: detail, image: UIImage(systemName: symbol))
        item.handler = { _, completion in
            Task { @MainActor in
                action()
                completion()
            }
        }
        return CarPlayRow(item: item, cover: cover)
    }

    private func albumRow(_ album: Album) -> CarPlayRow {
        row(album.name, detail: album.artistName, cover: album.coverArt, symbol: "square.stack") { [weak self] in
            self?.push(album.name, songs: self?.store.album(album.id)?.songs ?? album.songs)
        }
    }

    private func shuffleRow(_ songs: [Song]) -> CarPlayRow {
        row("Shuffle", symbol: "shuffle") { [weak self] in
            self?.store.player.shuffle(songs)
            self?.showNowPlaying()
        }
    }

    /// Rows that play their list from the tapped song.
    private func songRows(_ songs: [Song]) -> [CarPlayRow] {
        songs.prefix(CPListTemplate.maximumItemCount).enumerated().map { index, song in
            row(song.title, detail: song.artistName, cover: song.coverArt, symbol: "music.note") { [weak self] in
                self?.store.player.play(songs, at: index)
                self?.showNowPlaying()
            }
        }
    }

    /// Shows as many rows as the car allows, then loads their covers one at a time.
    private func show(_ rows: [CarPlayRow], header: [CarPlayRow] = [], in template: CPListTemplate) {
        let shown = header + rows.prefix(max(0, CPListTemplate.maximumItemCount - header.count))
        template.updateSections(shown.isEmpty ? [] : [CPListSection(items: shown.map(\.item))])
        guard let library = store.library else { return }
        let artwork = store.artwork
        Task { [weak self, weak template] in
            for row in shown {
                // Stop once the list has been replaced or the car has disconnected.
                guard self?.interface != nil,
                    template?.sections.first?.items.contains(where: { $0 === shown.first?.item }) == true
                else { return }
                guard let cover = row.cover,
                    let image = await artwork.image(id: cover, library: library, size: 200)
                else { continue }
                row.item.setImage(image)
            }
        }
    }

    // MARK: Pages

    private func push(_ title: String, songs: [Song]) {
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = ["No songs"]
        interface?.pushTemplate(template, animated: true, completion: nil)
        show(songRows(songs), header: songs.isEmpty ? [] : [shuffleRow(songs)], in: template)
    }

    private func push(_ artist: Artist) {
        let template = CPListTemplate(title: artist.name, sections: [])
        template.emptyViewTitleVariants = ["No albums"]
        interface?.pushTemplate(template, animated: true, completion: nil)
        let albums = store.albums.filter { $0.artistId == artist.id }
        let songs = store.songs(by: artist)
        show(albums.map(albumRow), header: songs.isEmpty ? [] : [shuffleRow(songs)], in: template)
    }

    // MARK: Now Playing

    private func configureNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.add(self)
        nowPlaying.updateNowPlayingButtons([
            CPNowPlayingShuffleButton { [weak self] _ in
                Task { @MainActor in self?.store.player.toggleShuffle() }
            },
            CPNowPlayingRepeatButton { [weak self] _ in
                Task { @MainActor in self?.store.player.cycleRepeat() }
            },
        ])
        // The buttons show their state from the remote commands, whichever screen changed it.
        queueChanges = store.player.$queue.sink { queue in
            let center = MPRemoteCommandCenter.shared()
            center.changeShuffleModeCommand.currentShuffleType = queue.shuffled ? .items : .off
            center.changeRepeatModeCommand.currentRepeatType =
                switch queue.repeatMode {
                case .off: .off
                case .one: .one
                case .all: .all
                }
            CPNowPlayingTemplate.shared.isUpNextButtonEnabled = !queue.upcoming.isEmpty
        }
    }

    private func showNowPlaying() {
        guard let interface, interface.topTemplate !== CPNowPlayingTemplate.shared else { return }
        if interface.templates.contains(CPNowPlayingTemplate.shared) {
            interface.pop(to: CPNowPlayingTemplate.shared, animated: true, completion: nil)
        } else {
            interface.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }
}

extension CarPlaySceneDelegate: @preconcurrency CPNowPlayingTemplateObserver {
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        let upcoming = store.player.queue.upcoming
        let rows = zip(upcoming.indices, upcoming).prefix(CPListTemplate.maximumItemCount).map { index, song in
            row(song.title, detail: song.artistName, cover: song.coverArt, symbol: "music.note") { [weak self] in
                self?.store.player.select(index)
                self?.showNowPlaying()
            }
        }
        let template = CPListTemplate(title: "Up Next", sections: [])
        interface?.pushTemplate(template, animated: true, completion: nil)
        show(rows, in: template)
    }
}

private struct CarPlayRow {
    let item: CPListItem
    let cover: String?
}
