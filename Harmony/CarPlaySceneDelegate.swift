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
    private var player: PlayerStore { store.player }
    private var interface: CPInterfaceController?
    private var images: CarPlayImages?
    private var tabs: [CarPlayPage] = []
    /// Lists opened from the tabs that are still on the screen's stack.
    private var pages: [CarPlayPage] = []
    /// The latest pass over the library; changes seen by earlier passes are ignored.
    private var observation = 0
    private var playerChanges: AnyCancellable?
    private var alert: (message: String, isError: Bool, template: CPAlertTemplate)?
    /// Apple's limit for audio apps, counting the tabs. Going past it is an error.
    private static let maximumDepth = 5

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController
    ) {
        connect(interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        disconnect()
    }

    func connect(_ interface: CPInterfaceController) {
        self.interface = interface
        images = CarPlayImages(traits: interface.carTraitCollection)
        tabs = [
            tab("Library", "music.note.square.stack", empty: "No music yet") { [weak self] in self?.home() ?? [] },
            tab("Playlists", "music.note.list", empty: "No playlists yet") { [weak self] in
                guard let self else { return [] }
                return [CarPlaySection(rows: store.playlists.map(row))]
            },
            tab("Artists", "music.microphone", empty: "No artists yet") { [weak self] in
                guard let self else { return [] }
                return list({ self.store.artists }, name: \.name, letter: \.name) { self.row($1) }
            },
            tab("Albums", "square.stack", empty: "No albums yet") { [weak self] in
                guard let self else { return [] }
                return list(
                    { self.store.albums }, name: \.name,
                    letter: store.albumOrder == .alphabeticalByName ? { $0.name } : nil
                ) { self.row($1) }
            },
        ]
        refresh()
        let root = CPTabBarTemplate(templates: tabs.prefix(CPTabBarTemplate.maximumTabCount).map(\.template))
        interface.setRootTemplate(root, animated: false) { _, _ in }
        configureNowPlaying()
        // The phone's window may never open, so the car also opens linked folders and looks for
        // changes and downloads.
        Task { await store.launch() }
    }

    func disconnect() {
        CPNowPlayingTemplate.shared.remove(self)
        playerChanges = nil
        observation += 1
        alert = nil
        pages = []
        tabs = []
        images = nil
        interface = nil
        // iOS may close the app soon after the car is gone.
        store.saveLibrary()
    }

    // MARK: Following the library

    private func tab(_ title: String, _ symbol: String, empty: String, content: @escaping () -> [CarPlaySection])
        -> CarPlayPage
    {
        let page = CarPlayPage(title: title, empty: empty) { [weak self] in
            self?.store.isLibraryLoaded == true ? content() : []
        }
        page.template.tabTitle = title
        page.template.tabImage = UIImage(systemName: symbol)
        page.template.showsSpinnerWhileEmpty = true
        return page
    }

    /// Fills every open list, and again whenever something they show changes.
    private func refresh() {
        guard interface != nil, let images else { return }
        observation += 1
        let current = observation
        withObservationTracking {
            let loaded = store.isLibraryLoaded
            for tab in tabs where tab.template.showsSpinnerWhileEmpty == loaded {
                tab.template.showsSpinnerWhileEmpty = !loaded
            }
            for page in tabs + pages { page.refresh(playing: player.current?.id, images: images) }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == current else { return }
                self.refresh()
            }
        }
    }

    // MARK: Lists

    private func home() -> [CarPlaySection] {
        guard !store.songs.isEmpty else { return [] }
        let favorites =
            store.favoritePlaylists.map(row) + store.favoriteAlbums.map(row) + store.favoriteArtists.map(row)
        // Some cars show twelve rows in all; leave space for the newest albums.
        let room = min(8, (CPListTemplate.maximumItemCount - 2) / 2)
        return [
            CarPlaySection(rows: [
                shuffleRow("Shuffle All") { [weak self] in self?.store.songs ?? [] },
                CarPlayRow(
                    id: "songs", title: "Songs", detail: counted(store.songs.count, "song"), symbol: "music.note",
                    accessory: .disclosureIndicator
                ) { [weak self] in await self?.openSongs() },
            ]),
            CarPlaySection(header: "Favorites", rows: Array(favorites.prefix(room))),
            CarPlaySection(
                header: "Recently Added",
                rows: store.recentAlbums.prefix(12).map { album in
                    var row = row(album)
                    // An album can be a favorite too.
                    row.id = "recent:" + row.id
                    return row
                }),
        ]
    }

    /// `items` as rows after the `first` ones. More than the car allows become rows that each open
    /// a part of the list, so everything can be reached. `items` is read again as the library changes.
    private func list<Item>(
        _ items: @escaping () -> [Item], in part: Range<Int>? = nil, first: [CarPlayRow] = [],
        name: @escaping (Item) -> String, letter: ((Item) -> String)?, row: @escaping (Int, Item) -> CarPlayRow
    ) -> [CarPlaySection] {
        let all = items()
        let range = part?.clamped(to: all.indices) ?? all.indices
        let top = CarPlaySection(rows: first)
        let room = CPListTemplate.maximumItemCount - first.count
        guard range.count > room else {
            let rows = range.map { row($0, all[$0]) }
            // Letters only help in a list that scrolls for a while.
            guard let letter, range.count > 20 else { return [top, CarPlaySection(rows: rows)] }
            let sections = ListSections.byLetter(all[range].map(letter))
            guard sections.count < CPListTemplate.maximumSectionCount else {
                return [top, CarPlaySection(rows: rows)]
            }
            return [top] + sections.map { CarPlaySection(letter: $0.letter, rows: Array(rows[$0.range])) }
        }
        let parts = ListSections.pieces(of: range, limit: room).map { part in
            let start = name(all[part.lowerBound]), end = name(all[part.upperBound - 1])
            return CarPlayRow(
                id: "part:\(part.lowerBound)", title: start, detail: "to \(end)", symbol: "list.bullet",
                accessory: .disclosureIndicator
            ) { [weak self] in
                await self?.open(
                    CarPlayPage(title: start) {
                        self?.list(items, in: part, name: name, letter: letter, row: row) ?? []
                    })
            }
        }
        return [top, CarPlaySection(rows: parts)]
    }

    private func songList(_ songs: @escaping () -> [Song], letter: ((Song) -> String)? = nil) -> [CarPlaySection] {
        let first = songs().isEmpty ? [] : [shuffleRow("Shuffle", songs)]
        return list(songs, first: first, name: \.title, letter: letter) { [weak self] index, song in
            self?.row(song) { await self?.play(songs(), at: index, expecting: song) }
                ?? CarPlayRow(id: song.id, title: song.title, symbol: "music.note") {}
        }
    }

    // MARK: Rows

    private func shuffleRow(_ title: String, _ songs: @escaping () -> [Song]) -> CarPlayRow {
        CarPlayRow(id: "shuffle", title: title, symbol: "shuffle") { [weak self] in
            guard let self else { return }
            let songs = songs()
            guard songs.contains(where: { self.store.isDownloaded($0.id) }) else {
                return show("These songs are still downloading from iCloud.", short: "Still downloading")
            }
            player.shuffle(songs)
            await openNowPlaying()
        }
    }

    private func row(_ song: Song, action: @escaping @MainActor () async -> Void) -> CarPlayRow {
        // Songs still downloading from iCloud can't play yet.
        let downloaded = store.isDownloaded(song.id)
        return CarPlayRow(
            id: song.id, title: song.title, detail: downloaded ? song.artistName : "Not downloaded",
            symbol: "music.note", cover: cover(song.coverArt), songID: song.id, accessory: downloaded ? .none : .cloud,
            action: action)
    }

    private func row(_ album: Album) -> CarPlayRow {
        CarPlayRow(
            id: "album:\(album.id)", title: album.name, detail: album.artistName, symbol: "square.stack",
            cover: cover(album.coverArt), accessory: .disclosureIndicator
        ) { [weak self] in await self?.open(album) }
    }

    private func row(_ artist: Artist) -> CarPlayRow {
        CarPlayRow(
            id: "artist:\(artist.id)", title: artist.name, symbol: "music.microphone", cover: photo(artist),
            accessory: .disclosureIndicator
        ) { [weak self] in await self?.open(artist) }
    }

    private func row(_ playlist: Playlist) -> CarPlayRow {
        let songs = store.songs(in: playlist)
        return CarPlayRow(
            id: "playlist:\(playlist.id)", title: playlist.name, detail: counted(songs.count, "song"),
            symbol: "music.note.list", cover: cover(songs.last { $0.coverArt != nil }?.coverArt),
            accessory: .disclosureIndicator
        ) { [weak self] in await self?.open(playlist) }
    }

    private func cover(_ id: String?) -> CarPlayRow.Cover? {
        guard let id, let library = store.library else { return nil }
        let artwork = store.artwork
        return CarPlayRow.Cover(key: id) { await artwork.image(id: id, library: library, size: $0) }
    }

    /// The artist's photo when the phone has already found one, or else an album cover. The car never
    /// looks artists up itself.
    private func photo(_ artist: Artist) -> CarPlayRow.Cover? {
        let profiles = store.artistProfiles
        guard UserDefaults.standard.object(forKey: "artistDetailsEnabled") as? Bool != false,
            let profile = profiles.cached(artist), let url = profile.photoURL
        else { return cover(artist.coverArt) }
        return CarPlayRow.Cover(key: url.absoluteString, round: true) { await profiles.photo(profile, size: $0) }
    }

    // MARK: Pages

    private func openSongs() async {
        await open(
            CarPlayPage(title: "Songs") { [weak self] in
                guard let self else { return [] }
                let letter: ((Song) -> String)? =
                    switch store.songOrder {
                    case .title: { $0.title }
                    case .artist: { $0.artistName }
                    case .album: { $0.album ?? "" }
                    case .recentlyAdded, .duration: nil
                    }
                return songList({ self.store.songs }, letter: letter)
            })
    }

    private func open(_ album: Album) async {
        await open(
            CarPlayPage(title: album.name) { [weak self] in
                self?.songList { self?.store.album(album.id)?.songs ?? [] } ?? []
            })
    }

    private func open(_ playlist: Playlist) async {
        await open(
            CarPlayPage(title: playlist.name) { [weak self] in
                self?.songList {
                    guard let self, let playlist = self.store.playlist(playlist.id) else { return [] }
                    return self.store.songs(in: playlist)
                } ?? []
            })
    }

    private func open(_ artist: Artist) async {
        await open(
            CarPlayPage(title: artist.name, empty: "No albums") { [weak self] in
                guard let self else { return [] }
                let albums = { self.store.albums.filter { $0.artistId == artist.id } }
                let first = albums().isEmpty ? [] : [shuffleRow("Shuffle") { self.store.songs(by: artist) }]
                return list(albums, first: first, name: \.name, letter: nil) { self.row($1) }
            })
    }

    private func open(_ page: CarPlayPage) async {
        guard let interface else { return }
        let stack = interface.templates
        pages.removeAll { page in !stack.contains { $0 === page.template } }
        pages.append(page)
        refresh()
        await push(page.template)
    }

    /// Opens a template, starting over from the tabs when the stack is full.
    private func push(_ template: CPTemplate) async {
        guard let interface else { return }
        if interface.templates.count >= Self.maximumDepth {
            _ = try? await interface.popToRootTemplate(animated: false)
        }
        // A refused push, such as while the car disconnects, leaves the screen as it was.
        _ = try? await interface.pushTemplate(template, animated: true)
    }

    // MARK: Playing

    /// Plays the list from the tapped row. The list may have changed since the row was drawn, so
    /// `song` is found again when it has moved.
    private func play(_ songs: [Song], at index: Int, expecting song: Song) async {
        guard store.isDownloaded(song.id) else {
            return show("“\(song.title)” is still downloading from iCloud.", short: "Still downloading")
        }
        let position =
            songs.indices.contains(index) && songs[index].id == song.id
            ? index : songs.firstIndex { $0.id == song.id }
        guard let position else { return }
        player.play(songs, at: position)
        await openNowPlaying()
    }

    private func openNowPlaying() async {
        let nowPlaying = CPNowPlayingTemplate.shared
        guard let interface, interface.topTemplate !== nowPlaying else { return }
        if interface.templates.contains(where: { $0 === nowPlaying }) {
            _ = try? await interface.pop(to: nowPlaying, animated: true)
        } else {
            await push(nowPlaying)
        }
    }

    private func configureNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.add(self)
        nowPlaying.updateNowPlayingButtons([
            CPNowPlayingShuffleButton { [weak self] _ in
                Task { @MainActor in self?.player.toggleShuffle() }
            },
            CPNowPlayingRepeatButton { [weak self] _ in
                Task { @MainActor in self?.player.cycleRepeat() }
            },
        ])
        // These publish just before they change, so the new values are read a moment later.
        playerChanges = player.$queue.map { _ in }.merge(with: player.$error.map { _ in })
            .sink { [weak self] in Task { @MainActor in self?.playerChanged() } }
    }

    private func playerChanged() {
        guard interface != nil else { return }
        let queue = player.queue
        // The buttons show their state from the remote commands, whichever screen changed it.
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = queue.shuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType =
            switch queue.repeatMode {
            case .off: .off
            case .one: .one
            case .all: .all
            }
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = !queue.upcoming.isEmpty
        nowPlaying.isAlbumArtistButtonEnabled = store.album(queue.current?.albumId) != nil
        refresh()
        if let error = player.error {
            show(error, short: "This song can’t be played", retry: true)
        } else if alert?.isError == true {
            closeAlert()
        }
    }

    // MARK: Alerts

    /// Says what went wrong on the car's screen; the phone may be locked or out of sight.
    private func show(_ message: String, short: String, retry: Bool = false) {
        guard let interface, alert?.message != message else { return }
        var actions = [
            CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in
                Task { @MainActor in self?.closeAlert() }
            }
        ]
        if retry {
            actions.append(
                CPAlertAction(title: "Try Again", style: .default) { [weak self] _ in
                    Task { @MainActor in
                        self?.closeAlert()
                        self?.player.retry()
                    }
                })
        }
        let template = CPAlertTemplate(titleVariants: [message, short], actions: actions)
        let replacing = alert != nil
        alert = (message, retry, template)
        Task {
            // Only one alert can be open.
            if replacing { _ = try? await interface.dismissTemplate(animated: false) }
            guard alert?.template === template else { return }
            _ = try? await interface.presentTemplate(template, animated: true)
        }
    }

    private func closeAlert() {
        guard alert != nil else { return }
        alert = nil
        interface?.dismissTemplate(animated: true) { _, _ in }
    }
}

extension CarPlaySceneDelegate: @preconcurrency CPNowPlayingTemplateObserver {
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        let page = CarPlayPage(title: "Up Next", empty: "Nothing up next") { [weak self] in
            guard let self else { return [] }
            let upcoming = player.queue.upcoming
            let rows = zip(upcoming.indices, upcoming).prefix(100).map { index, song in
                var row = self.row(song) { [weak self] in
                    guard let self else { return }
                    // The queue may have moved on since the row was drawn.
                    let songs = player.queue.songs
                    let position =
                        songs.indices.contains(index) && songs[index].id == song.id
                        ? index : player.queue.upcoming.firstIndex { $0.id == song.id }
                    guard let position else { return }
                    player.select(position)
                    await openNowPlaying()
                }
                row.songID = nil
                return row
            }
            return [CarPlaySection(rows: rows)]
        }
        Task { await open(page) }
    }

    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let album = store.album(player.current?.albumId) else { return }
        Task { await open(album) }
    }
}
