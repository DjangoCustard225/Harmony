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
    /// Kept while its screen is open, which only refers to it weakly.
    private var search: CarPlaySearch?
    /// The latest pass over the library; changes seen by earlier passes are ignored.
    private var observation = 0
    private var playerChanges: AnyCancellable?
    /// Whether Now Playing's star is filled; nil before the buttons are made.
    private var favoriteShown: Bool?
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
        search = nil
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
            if favoriteShown != nil { updateNowPlayingButtons() }
            for page in tabs + pages { page.refresh(playing: player.current?.id, images: images) }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == current else { return }
                self.refresh()
            }
        }
    }

    // MARK: Lists

    /// Laid out like Apple Music's Library: favorites in place of its pins, then buttons, then new albums.
    private func home() -> [CarPlaySection] {
        guard !store.songs.isEmpty else { return [] }
        let favorites = favorites()
        var buttons = [
            CarPlayRow(id: "songs", title: "Songs", symbol: "music.note") { [weak self] in await self?.openSongs() }
        ]
        if !favorites.isEmpty {
            buttons.append(
                CarPlayRow(id: "favorites", title: "Favorites", symbol: "star") { [weak self] in
                    await self?.openFavorites()
                })
        }
        buttons += [
            shuffleRow("Shuffle All") { [weak self] in self?.store.songs ?? [] },
            CarPlayRow(id: "search", title: "Search", symbol: "magnifyingglass") { [weak self] in
                await self?.openSearch()
            },
        ]
        return [
            // Six at most, as in Apple Music.
            CarPlaySection(rows: Array(favorites.prefix(6)), shelf: .init(id: "pins")),
            CarPlaySection(rows: buttons, shelf: .init(id: "buttons", style: .buttons, wraps: true)),
            CarPlaySection(
                rows: store.recentAlbums.prefix(12).map(row),
                shelf: .init(id: "recent", title: "Recently Added", wraps: true) { [weak self] in
                    await self?.openRecentlyAdded()
                }),
        ]
    }

    /// Favorite songs share one row, which opens them as a list.
    private func favorites() -> [CarPlayRow] {
        let songs = store.favoriteSongs
        var rows: [CarPlayRow] = []
        if !songs.isEmpty {
            rows.append(
                CarPlayRow(
                    id: "favorite songs", title: "Favorite Songs", detail: counted(songs.count, "song"),
                    symbol: "star.fill", accessory: .disclosureIndicator
                ) { [weak self] in
                    await self?.open(
                        CarPlayPage(title: "Favorite Songs") {
                            self?.songList { self?.store.favoriteSongs ?? [] } ?? []
                        })
                })
        }
        return rows + store.favoritePlaylists.map(row) + store.favoriteAlbums.map(row)
            + store.favoriteArtists.map(row)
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

    /// Pages with a header have its Shuffle button. `artist` is the one the page already names, and an album's
    /// own page shows its cover once instead of beside every song.
    private func songList(
        _ songs: @escaping () -> [Song], letter: ((Song) -> String)? = nil, hasHeader: Bool = false,
        artist: String? = nil, showsCovers: Bool = true
    ) -> [CarPlaySection] {
        let first = hasHeader || songs().count < 2 ? [] : [shuffleRow("Shuffle", songs)]
        return list(songs, first: first, name: \.title, letter: letter) { [weak self] index, song in
            guard let self else { return CarPlayRow(id: song.id, title: song.title) {} }
            var row = row(song) { [weak self] in await self?.play(songs(), at: index, expecting: song) }
            if song.artistName == artist, store.isDownloaded(song.id) { row.detail = nil }
            if !showsCovers {
                row.symbol = nil
                row.cover = nil
            }
            return row
        }
    }

    // MARK: Headers

    /// Play, Shuffle when there's something to shuffle, and Favorite.
    private func buttons(_ id: String, _ kind: Favorites.Kind, songs: @escaping () -> [Song])
        -> [CarPlayHeader.Button]
    {
        let count = songs().count
        var buttons: [CarPlayHeader.Button] = []
        if count > 0 {
            buttons.append(.init(title: "Play", symbol: "play.fill") { [weak self] in await self?.playAll(songs()) })
        }
        if count > 1 {
            buttons.append(
                .init(title: "Shuffle", symbol: "shuffle") { [weak self] in
                    await self?.playAll(songs(), shuffled: true)
                })
        }
        let favorite = store.isFavorite(id, as: kind)
        buttons.append(
            .init(title: favorite ? "Favorited" : "Favorite", symbol: favorite ? "star.fill" : "star") { [weak self] in
                self?.store.toggleFavorite(id, as: kind)
            })
        return buttons
    }

    // MARK: Rows

    private func shuffleRow(_ title: String, _ songs: @escaping () -> [Song]) -> CarPlayRow {
        CarPlayRow(id: "shuffle", title: title, symbol: "shuffle") { [weak self] in
            await self?.playAll(songs(), shuffled: true)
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

    private func openFavorites() async {
        await open(
            CarPlayPage(title: "Favorites", empty: "No favorites yet") { [weak self] in
                self.map { [CarPlaySection(rows: $0.favorites())] } ?? []
            })
    }

    private func openRecentlyAdded() async {
        await open(
            CarPlayPage(title: "Recently Added", empty: "No albums yet") { [weak self] in
                self.map { [CarPlaySection(rows: $0.store.recentAlbums.map($0.row))] } ?? []
            })
    }

    private func openSearch() async {
        guard let images else { return }
        let search = CarPlaySearch(images: images) { [weak self] in
            await self?.search($0) ?? []
        } showAll: { [weak self] rows in
            await self?.open(
                CarPlayPage(title: "Search Results", empty: "No results") { [CarPlaySection(rows: rows)] })
        }
        self.search = search
        await push(search.template)
    }

    /// A few artists and albums, then songs, which play on from the one tapped.
    private func search(_ text: String) async -> [CarPlayRow] {
        let found = await store.search(text)
        let songs = found.songs
        // An album and its title song often share a name, so each row says what it is.
        let artists = found.artists.prefix(3).map { artist in
            var row = row(artist)
            row.detail = "Artist"
            return row
        }
        let albums = found.albums.prefix(5).map { album in
            var row = row(album)
            row.detail = "Album · \(album.artistName)"
            return row
        }
        return artists + albums
            + songs.prefix(100).enumerated().map { index, song in
                var row = row(song) { [weak self] in await self?.play(songs, at: index, expecting: song) }
                if store.isDownloaded(song.id) { row.detail = "Song · \(song.artistName)" }
                return row
            }
    }

    private func open(_ album: Album) async {
        let songs = { [weak self] in self?.store.album(album.id)?.songs ?? [] }
        await open(
            CarPlayPage(title: album.name) { [weak self] in
                guard let self else { return nil }
                return CarPlayHeader(
                    title: album.name, subtitle: album.artistName, symbol: "square.stack", cover: cover(album.coverArt),
                    buttons: buttons(album.id, .album, songs: songs))
            } content: { [weak self] in
                self?.songList(songs, hasHeader: true, artist: album.artistName, showsCovers: false) ?? []
            })
    }

    private func open(_ playlist: Playlist) async {
        let songs = { [weak self] () -> [Song] in
            guard let self, let playlist = store.playlist(playlist.id) else { return [] }
            return store.songs(in: playlist)
        }
        await open(
            CarPlayPage(title: playlist.name) { [weak self] in
                guard let self else { return nil }
                let songs = songs()
                return CarPlayHeader(
                    title: playlist.name, subtitle: counted(songs.count, "song"), symbol: "music.note.list",
                    cover: cover(songs.last { $0.coverArt != nil }?.coverArt),
                    buttons: buttons(playlist.id, .playlist) { [weak self] in
                        self?.store.playlist(playlist.id).flatMap { self?.store.songs(in: $0) } ?? []
                    })
            } content: { [weak self] in
                self?.songList(songs, hasHeader: true) ?? []
            })
    }

    private func open(_ artist: Artist) async {
        let albums = { [weak self] in self?.store.albums.filter { $0.artistId == artist.id } ?? [] }
        let songs = { albums().flatMap(\.songs) }
        await open(
            CarPlayPage(title: artist.name, empty: "No albums") { [weak self] in
                guard let self else { return nil }
                let albums = albums()
                // An artist with one album shows its songs, so the album is named here.
                let subtitle =
                    albums.count == 1
                    ? albums[0].name : "\(counted(albums.count, "album")) · \(counted(songs().count, "song"))"
                var cover = photo(artist)
                cover?.round = false
                return CarPlayHeader(
                    title: artist.name, subtitle: subtitle, symbol: "music.microphone", cover: cover,
                    buttons: buttons(artist.id, .artist, songs: songs))
            } content: { [weak self] in
                guard let self else { return [] }
                if albums().count == 1 { return songList(songs, hasHeader: true, artist: artist.name) }
                return list(albums, name: \.name, letter: nil) { [weak self] _, album in
                    guard let self else { return CarPlayRow(id: album.id, title: album.name) {} }
                    var row = row(album)
                    row.detail = [album.year.map(String.init), counted(album.songs.count, "song")]
                        .compactMap(\.self).joined(separator: " · ")
                    return row
                }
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

    private func playAll(_ songs: [Song], shuffled: Bool = false) async {
        guard songs.contains(where: { store.isDownloaded($0.id) }) else {
            return show("These songs are still downloading from iCloud.", short: "Still downloading")
        }
        if shuffled { player.shuffle(songs) } else { player.play(songs) }
        await openNowPlaying()
    }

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
        favoriteShown = nil
        updateNowPlayingButtons()
        // These publish just before they change, so the new values are read a moment later.
        playerChanges = player.$queue.map { _ in }.merge(with: player.$error.map { _ in })
            .sink { [weak self] in Task { @MainActor in self?.playerChanged() } }
    }

    /// The star shows whether the playing song is a favorite. Its picture can't be changed, so the buttons are
    /// made again when that does.
    private func updateNowPlayingButtons() {
        let favorite = player.current.map { store.isFavorite($0.id, as: .song) } ?? false
        guard favorite != favoriteShown else { return }
        favoriteShown = favorite
        let star = UIImage(
            systemName: favorite ? "star.fill" : "star",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: CPNowPlayingButtonMaximumImageSize.height * 0.8, weight: .medium))
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([
            CPNowPlayingShuffleButton { [weak self] _ in
                Task { @MainActor in self?.player.toggleShuffle() }
            },
            CPNowPlayingRepeatButton { [weak self] _ in
                Task { @MainActor in self?.player.cycleRepeat() }
            },
            CPNowPlayingImageButton(image: star ?? UIImage()) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let song = self.player.current else { return }
                    self.store.toggleFavorite(song.id, as: .song)
                }
            },
            CPNowPlayingMoreButton { [weak self] _ in
                Task { @MainActor in await self?.openMore() }
            },
        ])
    }

    /// Where the playing song can lead, as a menu.
    private func openMore() async {
        guard let interface, interface.presentedTemplate == nil, let song = player.current else { return }
        var actions: [CPAlertAction] = []
        func add(_ title: String, _ style: CPAlertAction.Style = .default, _ action: @escaping () async -> Void) {
            actions.append(
                CPAlertAction(title: title, style: style) { [weak self] _ in
                    Task { @MainActor in
                        _ = try? await self?.interface?.dismissTemplate(animated: true)
                        await action()
                    }
                })
        }
        if let album = store.album(song.albumId) {
            add("Go to Album") { [weak self] in await self?.open(album) }
        }
        if let artist = store.artistPage(for: song) {
            add("Go to Artist") { [weak self] in await self?.open(artist) }
        }
        guard !actions.isEmpty else { return }
        add("Cancel", .cancel) {}
        let sheet = CPActionSheetTemplate(title: song.title, message: song.artistName, actions: actions)
        _ = try? await interface.presentTemplate(sheet, animated: true)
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
        let replacing = interface.presentedTemplate != nil
        alert = (message, retry, template)
        Task {
            // Only one alert or menu can be open.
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
