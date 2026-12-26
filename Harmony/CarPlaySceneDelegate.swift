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

    /// A widget on the car's screen was tapped, which can also be what opens Harmony there.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        self.scene(scene, openURLContexts: options.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for link in contexts.compactMap({ WidgetLink($0.url) }) { Task { await open(link) } }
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
        #if SIRI
            // While the car keeps the keyboard closed, a row at the top asks Siri instead.
            for tab in tabs {
                tab.template.assistantCellConfiguration = CPAssistantCellConfiguration(
                    position: .top, visibility: .whileLimitedUIActive, assistantAction: .playMedia)
            }
        #endif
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
        if !store.genres.isEmpty {
            buttons.append(
                CarPlayRow(id: "genres", title: "Genres", symbol: "guitars") { [weak self] in
                    await self?.openGenres()
                })
        }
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

    /// `items` as rows between the `first` and `last` ones. More than the car allows become rows that each open
    /// a part of the list, so everything can be reached. `items` is read again as the library changes.
    private func list<Item>(
        _ items: @escaping () -> [Item], in part: Range<Int>? = nil, first: [CarPlayRow] = [],
        last: [CarPlayRow] = [],
        name: @escaping (Item) -> String, letter: ((Item) -> String)?, row: @escaping (Int, Item) -> CarPlayRow
    ) -> [CarPlaySection] {
        let all = items()
        let range = part?.clamped(to: all.indices) ?? all.indices
        let top = CarPlaySection(rows: first), bottom = CarPlaySection(rows: last)
        let room = CPListTemplate.maximumItemCount - first.count - last.count
        guard range.count > room else {
            let rows = range.map { row($0, all[$0]) }
            // Letters only help in a list that scrolls for a while.
            guard let letter, range.count > 20 else { return [top, CarPlaySection(rows: rows), bottom] }
            let sections = ListSections.byLetter(all[range].map(letter))
            guard sections.count + 2 <= CPListTemplate.maximumSectionCount else {
                return [top, CarPlaySection(rows: rows), bottom]
            }
            return [top] + sections.map { CarPlaySection(letter: $0.letter, rows: Array(rows[$0.range])) } + [bottom]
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
        return [top, CarPlaySection(rows: parts), bottom]
    }

    /// Pages with a header have its Shuffle button. `artist` is the one the page already names, and an album's
    /// own page shows its cover once instead of beside every song.
    private func songList(
        _ songs: @escaping () -> [Song], letter: ((Song) -> String)? = nil, hasHeader: Bool = false,
        artist: String? = nil, showsCovers: Bool = true, last: [CarPlayRow] = []
    ) -> [CarPlaySection] {
        let first = hasHeader || songs().count < 2 ? [] : [shuffleRow("Shuffle", songs)]
        return list(songs, first: first, last: last, name: \.title, letter: letter) { [weak self] index, song in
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

    private func openGenres() async {
        await open(
            CarPlayPage(title: "Genres", empty: "No genres yet") { [weak self] in
                guard let self else { return [] }
                let genres = {
                    self.store.genres.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
                return list(genres, name: \.name, letter: \.name) { [weak self] _, genre in
                    CarPlayRow(
                        id: "genre:\(genre.name)", title: genre.name, detail: counted(genre.albumIDs.count, "album"),
                        symbol: "guitars", accessory: .disclosureIndicator
                    ) { await self?.openGenre(genre.name) }
                }
            })
    }

    private func openGenre(_ name: String) async {
        let albums = { [weak self] () -> [Album] in
            guard let self, let genre = store.genres.first(where: { $0.name == name }) else { return [] }
            return genre.albumIDs.compactMap { self.store.album($0) }
        }
        await open(
            CarPlayPage(title: name, empty: "No albums") { [weak self] in
                guard let self, !albums().isEmpty else { return [] }
                let shuffle = shuffleRow("Shuffle") { albums().flatMap(\.songs) }
                return list(albums, first: [shuffle], name: \.name, letter: nil) { self.row($1) }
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
        // Leads to the artist's other albums, as in Apple Music.
        let more = { [weak self] () -> [CarPlayRow] in
            guard let self, let artist = store.artist(album.artistId), artist.albums.count > 1 else { return [] }
            return [
                CarPlayRow(
                    id: "more", title: "More by \(artist.name)", symbol: "music.microphone",
                    accessory: .disclosureIndicator
                ) { [weak self] in await self?.open(artist) }
            ]
        }
        await open(
            CarPlayPage(title: album.name, bar: bar(album.name, songs: songs)) { [weak self] in
                guard let self else { return nil }
                return CarPlayHeader(
                    title: album.name, subtitle: album.artistName, symbol: "square.stack", cover: cover(album.coverArt),
                    buttons: buttons(album.id, .album, songs: songs))
            } content: { [weak self] in
                self?.songList(songs, hasHeader: true, artist: album.artistName, showsCovers: false, last: more()) ?? []
            })
    }

    private func open(_ playlist: Playlist) async {
        let songs = { [weak self] () -> [Song] in
            guard let self, let playlist = store.playlist(playlist.id) else { return [] }
            return store.songs(in: playlist)
        }
        await open(
            CarPlayPage(title: playlist.name, bar: bar(playlist.name, songs: songs)) { [weak self] in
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
            CarPlayPage(title: artist.name, empty: "No albums", bar: bar(artist.name, songs: songs)) {
                [weak self] in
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

    /// Opens a template. When the stack is full, Now Playing makes room, as the car always has a button for it,
    /// or else it starts over from the tabs.
    private func push(_ template: CPTemplate) async {
        guard let interface else { return }
        if interface.templates.count >= Self.maximumDepth {
            if interface.topTemplate === CPNowPlayingTemplate.shared {
                _ = try? await interface.popTemplate(animated: false)
            } else {
                _ = try? await interface.popToRootTemplate(animated: false)
            }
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
            // The car may also send these as remote commands, so they set the new state instead of flipping it later.
            CPNowPlayingShuffleButton { [weak self] _ in
                guard let player = self?.player else { return }
                let shuffled = !player.queue.shuffled
                Task { @MainActor in player.setShuffled(shuffled) }
            },
            CPNowPlayingRepeatButton { [weak self] _ in
                guard let player = self?.player else { return }
                let mode = player.queue.repeatMode.next
                Task { @MainActor in player.setRepeat(mode) }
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

    /// What can be done with the playing song, and where it can lead. Tapping its album's name opens the album.
    private func openMore() async {
        guard let song = player.current else { return }
        var choices = [
            Choice("Add to Playlist") { [weak self] in await self?.openPlaylistPicker { [song] } }
        ]
        if let artist = store.artistPage(for: song) {
            choices.append(Choice("Go to Artist") { [weak self] in await self?.open(artist) })
        }
        await choose(song.title, message: song.artistName, from: choices)
    }

    private func playerChanged() {
        guard interface != nil else { return }
        let queue = player.queue
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = !queue.upcoming.isEmpty
        nowPlaying.isAlbumArtistButtonEnabled = store.album(queue.current?.albumId) != nil
        refresh()
        if player.error != nil {
            // The phone says how to fix it. The car may not ask anyone to pick up their phone.
            let title = player.current.map { "“\($0.title)”" } ?? "This song"
            show("\(title) can’t be played.", short: "Can’t play this song", retry: true)
        } else if alert?.isError == true {
            closeAlert()
        }
    }

    // MARK: Menus

    private struct Choice {
        let title: String
        let style: CPAlertAction.Style
        let action: @MainActor () async -> Void

        init(
            _ title: String, _ style: CPAlertAction.Style = .default,
            action: @escaping @MainActor () async -> Void
        ) {
            self.title = title
            self.style = style
            self.action = action
        }
    }

    /// Asks with a menu, which holds two choices at most: the car drops any after the third, and one is Cancel.
    private func choose(_ title: String, message: String? = nil, from choices: [Choice]) async {
        guard let interface, interface.presentedTemplate == nil else { return }
        let actions = (choices + [Choice("Cancel", .cancel) {}]).map { choice in
            CPAlertAction(title: choice.title, style: choice.style) { [weak self] _ in
                Task { @MainActor in
                    _ = try? await self?.interface?.dismissTemplate(animated: true)
                    await choice.action()
                }
            }
        }
        let sheet = CPActionSheetTemplate(title: title, message: message, actions: actions)
        _ = try? await interface.presentTemplate(sheet, animated: true)
    }

    /// The buttons at the top of an album, artist or playlist, for what its header has no room for.
    private func bar(_ title: String, songs: @escaping () -> [Song]) -> () -> [CarPlayBarButton] {
        { [weak self] in
            guard self != nil, !songs().isEmpty else { return [] }
            return [
                CarPlayBarButton(title: "Add to Playlist", symbol: "music.note.list") { [weak self] in
                    await self?.openPlaylistPicker(songs)
                },
                CarPlayBarButton(title: "Queue", symbol: "text.line.first.and.arrowtriangle.forward") { [weak self] in
                    await self?.choose(
                        title,
                        from: [
                            Choice("Play Next") { [weak self] in self?.queue(songs(), next: true) },
                            Choice("Add to Queue") { [weak self] in self?.queue(songs(), next: false) },
                        ])
                },
            ]
        }
    }

    private func queue(_ songs: [Song], next: Bool) {
        guard songs.contains(where: { store.isDownloaded($0.id) }) else {
            return show("These songs are still downloading from iCloud.", short: "Still downloading")
        }
        if next { player.playNext(songs) } else { player.addToQueue(songs) }
    }

    /// The playlists, newest first, to add songs to. The row says "Added" for a moment before the page closes.
    private func openPlaylistPicker(_ songs: @escaping () -> [Song]) async {
        var added: String?
        weak var picker: CarPlayPage?
        let finish = { [weak self] (id: String) in
            added = id
            self?.refresh()
            try? await Task.sleep(for: .seconds(0.8))
            guard let self, let interface, interface.topTemplate === picker?.template else { return }
            _ = try? await interface.popTemplate(animated: true)
        }
        let page = CarPlayPage(title: "Add to Playlist") { [weak self] in
            guard let self else { return [] }
            let new = CarPlayRow(id: "new", title: "New Playlist", symbol: "plus") { [weak self] in
                guard added == nil, let playlist = self?.store.createPlaylist(songs: songs()) else { return }
                await finish(playlist.id)
            }
            let rows = store.playlists.reversed().map { playlist in
                var row = CarPlayRow(
                    id: playlist.id, title: playlist.name, symbol: "music.note.list",
                    cover: self.row(playlist).cover
                ) { [weak self] in
                    guard let self, added == nil, let playlist = store.playlist(playlist.id) else { return }
                    // Songs it already has aren't added twice.
                    let known = Set(playlist.songIDs)
                    store.addToPlaylist(songs().filter { !known.contains($0.id) }, playlist)
                    await finish(playlist.id)
                }
                row.detail = added == playlist.id ? "Added" : counted(self.store.songs(in: playlist).count, "song")
                return row
            }
            return [CarPlaySection(rows: added == nil ? [new] : []), CarPlaySection(rows: rows)]
        }
        picker = page
        await open(page)
    }

    // MARK: Up Next

    private func openUpNext() async {
        var editing = false
        let page = CarPlayPage(title: "Up Next", empty: "Nothing up next") { [weak self] in
            guard let self, !player.queue.upcoming.isEmpty else {
                editing = false
                return []
            }
            let edit = CarPlayBarButton(title: editing ? "Done" : "Edit") { [weak self] in
                editing.toggle()
                self?.refresh()
            }
            guard editing else { return [edit] }
            let clear = CarPlayBarButton(title: "Clear") { [weak self] in
                await self?.choose(
                    "Clear Up Next?",
                    from: [Choice("Clear", .destructive) { [weak self] in self?.player.clearUpNext() }])
            }
            return [edit, clear]
        } content: { [weak self] in
            guard let self else { return [] }
            let upcoming = player.queue.upcoming
            let rows = zip(upcoming.indices, upcoming).prefix(100).map { index, song in
                var row = self.row(song) { [weak self] in
                    guard let self, let position = upcomingPosition(of: song, near: index) else { return }
                    if editing { return await editUpNext(song, at: position) }
                    player.select(position)
                    await openNowPlaying()
                }
                row.songID = nil
                if editing { row.accessory = .disclosureIndicator }
                return row
            }
            return [CarPlaySection(rows: rows)]
        }
        await open(page)
    }

    /// Where a song that's still to come is now, as the queue may have moved on since its row was drawn.
    private func upcomingPosition(of song: Song, near index: Int) -> Int? {
        let queue = player.queue
        if queue.upcoming.indices.contains(index), queue.songs[index].id == song.id { return index }
        return queue.upcoming.firstIndex { $0.id == song.id }
    }

    private func editUpNext(_ song: Song, at index: Int) async {
        let upcoming = player.queue.upcoming
        /// The queue may move on while the menu is open.
        func change(_ change: @escaping (PlayerStore, Int) -> Void) -> @MainActor () async -> Void {
            { [weak self] in
                guard let self, let position = upcomingPosition(of: song, near: index) else { return }
                change(player, position)
            }
        }
        let move =
            index == upcoming.startIndex
            ? Choice("Play Last", action: change { $0.moveInUpNext(from: $1, to: $0.queue.upcoming.endIndex - 1) })
            : Choice("Play Next", action: change { $0.moveInUpNext(from: $1, to: $0.queue.upcoming.startIndex) })
        let remove = Choice("Remove", .destructive, action: change { $0.removeFromUpNext(at: $1) })
        await choose(song.title, message: song.artistName, from: upcoming.count > 1 ? [move, remove] : [remove])
    }

    // MARK: Links

    private func open(_ link: WidgetLink) async {
        await store.waitUntilLoaded()
        // Tapping a widget opens Harmony before its screen has connected.
        for _ in 0..<20 where interface == nil { try? await Task.sleep(for: .milliseconds(100)) }
        switch link {
        case .player: if player.current != nil { await openNowPlaying() }
        case .album(let id): if let album = store.album(id) { await open(album) }
        case .artist(let id): if let artist = store.artist(id) { await open(artist) }
        case .playlist(let id): if let playlist = store.playlist(id) { await open(playlist) }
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
        Task { await openUpNext() }
    }

    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let album = store.album(player.current?.albumId) else { return }
        Task { await open(album) }
    }
}
