import SwiftUI
import Observation
import HarmonyCore

@MainActor
@Observable
final class AppStore {
    /// One store for the phone's window and the car's screen; either can open first.
    static let shared = AppStore()

    private(set) var library: LocalMusicLibrary?
    private(set) var sessionID = UUID()
    private(set) var albums: [Album] = []
    /// The newest albums, for the Library tab.
    private(set) var recentAlbums: [Album] = []
    private(set) var artists: [Artist] = []
    /// Genres with the most albums first.
    private(set) var genres: [Genre] = []
    private(set) var songs: [Song] = []
    var albumOrder =
        AlbumOrder(rawValue: UserDefaults.standard.string(forKey: "albumOrder") ?? "") ?? .alphabeticalByName
    {
        didSet {
            UserDefaults.standard.set(albumOrder.rawValue, forKey: "albumOrder")
            albums = albumOrder == .newest ? catalog.newestAlbums : catalog.albums
        }
    }
    var songOrder = SongSortOrder(rawValue: UserDefaults.standard.string(forKey: "songSortOrder") ?? "") ?? .title {
        didSet {
            UserDefaults.standard.set(songOrder.rawValue, forKey: "songSortOrder")
            Task { await refreshLibrary() }
        }
    }
    var songSortReversed = UserDefaults.standard.bool(forKey: "songSortReversed") {
        didSet {
            UserDefaults.standard.set(songSortReversed, forKey: "songSortReversed")
            Task { await refreshLibrary() }
        }
    }
    /// A problem to tell about.
    var notice: Notice?
    /// The latest thing to confirm in passing.
    var confirmation: Confirmation?
    func confirm(_ text: String, symbol: String) { confirmation = Confirmation(text: text, symbol: symbol) }
    var importMode: MusicImportMode?
    private(set) var importing = false
    private(set) var refreshingMetadata = false
    private(set) var refreshingLibrary = false
    private(set) var reviewingDuplicates = false
    private(set) var duplicateGroups: [[LocalTrack]] = []
    /// Same song in different files (e.g. retagged); only removed when the user picks copies.
    private(set) var similarGroups: [[LocalTrack]] = []
    private(set) var duplicateWarnings: [String] = []
    private(set) var duplicateProgress = ""
    private(set) var duplicateResult: String?
    private(set) var duplicateScanFailed = false
    private(set) var removingDuplicates = false
    var libraryBusy: Bool { importing || refreshingMetadata || refreshingLibrary || reviewingDuplicates }
    private(set) var importProgress = ""
    /// False while only a background rescan of linked folders runs, which shows no banner.
    private(set) var importShowsProgress = false
    /// Whether a background rescan is taking long enough to mention on the pages about the library.
    private var scanIsSlow = false
    var showsLibraryProgress: Bool { importShowsProgress || scanIsSlow || refreshingLibrary }
    private struct ImportSummary {
        var added = 0
        var duplicates = 0
        /// Identical copies deleted from Harmony's own folder during a refresh.
        var removedCopies = 0
        var missing = 0
        var moved = 0
        var downloading = 0
        var failures: [String] = []
        var changedLibrary: Bool { added > 0 || removedCopies > 0 || missing > 0 || moved > 0 }
        mutating func merge(_ other: ImportSummary) {
            added += other.added
            duplicates += other.duplicates
            removedCopies += other.removedCopies
            missing += other.missing
            moved += other.moved
            downloading += other.downloading
            failures += other.failures
        }
    }
    private enum ImportSelection {
        case files([URL])
        /// Links a folder, or reconnects the linked folder with the given ID.
        case link(URL, replacing: String?)
        /// Rescans a linked folder. Quiet rescans (at launch) only report through the library.
        case sync(String, quiet: Bool)
    }
    /// Set before showing the folder picker to reconnect a linked folder instead of adding one.
    var reconnectingFolderID: String?
    private var pendingImports: [ImportSelection] = []
    private var playlistLibrary: PlaylistLibrary?
    private(set) var playlists: [Playlist] = []
    /// Songs waiting for a name from the "New Playlist" prompt; an empty list makes an empty playlist.
    var newPlaylistRequest: [Song]?
    /// Starred songs, albums, artists and playlists, saved in Favorites.json beside the library.
    private(set) var favorites = Favorites()
    @ObservationIgnored private let favoritesWriter = FileWriter(LibraryLocations.favorites)
    /// A page the player asked to open. The current tab pushes it once the player has closed.
    var pageRequest: LibraryPage?
    /// Where the mini player is, for the player to grow out of.
    @ObservationIgnored let miniPlayer = MiniPlayerAnchor()
    /// Lyrics or the queue, to show when the player opens.
    var playerPanelRequest: PlayerPanel?
    /// A song waiting for the user to confirm "Remove from Harmony".
    var songRemovalRequest: Song?
    /// Bumped whenever `refreshLibrary` reads the index, for views that read it directly.
    private(set) var libraryRevision = 0
    /// The library grouped and sorted for its pages, with songs and albums by ID so pages and
    /// playlists don't search the whole library.
    private var catalog = LibraryCatalog()
    /// False until the library has been read, which happens off the main thread after launch.
    private(set) var isLibraryLoaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    let player: PlayerStore
    let artwork: ArtworkCache
    let appearance = ArtworkAppearance()
    /// The pictures on genre tiles, shared by the Genres and Search pages.
    @ObservationIgnored let genreArt = GenreArt()
    let artistProfiles: ArtistProfileStore
    let motionArtwork: MotionArtworkStore
    /// Gets artist and album info ready ahead of time, and clears what's no longer needed.
    @ObservationIgnored private let infoKeeper: LibraryInfoKeeper

    init() {
        let artwork = ArtworkCache()
        self.artwork = artwork
        // One for both, so together they stay under Apple's limit for searches.
        let client = ArtistProfileClient()
        artistProfiles = ArtistProfileStore(client: client)
        let motionArtwork = MotionArtworkStore(client: client)
        self.motionArtwork = motionArtwork
        infoKeeper = LibraryInfoKeeper(profiles: artistProfiles, covers: motionArtwork)
        self.player = PlayerStore(artwork: artwork, motionArtwork: motionArtwork)
        // Reading a large library takes a moment, so the first screen doesn't wait for it. iOS can also
        // get this far ahead of time, before any file can be read.
        loading = Task {
            while !LibraryLocations.areReadable, !UIApplication.shared.isProtectedDataAvailable {
                try? await Task.sleep(for: .seconds(1))
            }
            await loadPlaylistsAndFavorites()
            await loadLibrary()
        }
        player.isPlayable = { [weak self] in self?.isDownloaded($0) ?? true }
        infoKeeper.contents = { [weak self] in
            guard let self, isLibraryLoaded, library != nil, !libraryBusy else { return nil }
            return (songs, catalog.newestAlbums)
        }
    }

    // MARK: Library

    /// Playlists and favorites as read from disk, before they're shown.
    private struct SavedLists: Sendable {
        var moveError: Error?
        let playlists: Result<PlaylistCollection?, Error>
        let favorites: Result<Favorites?, Error>

        @concurrent static func read() async -> SavedLists {
            // Earlier versions kept these beside the music, where Files showed them.
            let moved = Result { try LibraryLocations.moveSavedData() }
            var lists = SavedLists(
                playlists: Result { try LibraryLocations.read(LibraryLocations.playlists) },
                favorites: Result { try LibraryLocations.read(LibraryLocations.favorites) })
            if case .failure(let error) = moved { lists.moveError = error }
            return lists
        }
    }

    private func loadPlaylistsAndFavorites() async {
        let saved = await SavedLists.read()
        if let error = saved.moveError {
            notice = Notice("Couldn’t Set Up Harmony’s Folders", error)
        }
        let playlistLibrary = PlaylistLibrary(saved.playlists)
        self.playlistLibrary = playlistLibrary
        playlists = playlistLibrary.collection.playlists
        if let error = playlistLibrary.loadError {
            notice = Notice("Couldn’t Open Your Playlists", error)
        }
        do { favorites = try saved.favorites.get() ?? Favorites() } catch {
            notice = Notice("Couldn’t Open Your Favorites", error)
        }
    }

    /// Reads the library and sorts it for its pages off the main thread.
    private func loadLibrary() async {
        let order = songOrder, reversed = songSortReversed
        do {
            let (stored, catalog, queue) = try await Task.detached(priority: .userInitiated) {
                let stored = try LocalMusicLibrary.read()
                let catalog = LibraryCatalog(index: stored.index, songOrder: order, reversed: reversed)
                return (stored, catalog, PlayerStore.savedQueue { catalog.songsByID[$0] })
            }.value
            let library = LocalMusicLibrary(stored)
            library.onSaveFailure = { [weak self] error in
                self?.notice = Notice("Couldn’t Save Your Library", error)
            }
            self.library = library
            player.configure(library: library)
            libraryRevision += 1
            apply(catalog)
            // The order may have changed while the library was read.
            if songOrder != order || songSortReversed != reversed { Task { await refreshLibrary() } }
            player.restoreSession(queue)
        } catch { notice = Notice("Couldn’t Open Your Library", error) }
        isLibraryLoaded = true
    }
    /// Waits until the library has been read; library work started before then waits here.
    func waitUntilLoaded() async { await loading?.value }
    @ObservationIgnored private var launching: Task<Void, Never>?
    @ObservationIgnored private var launched = false
    /// Opens linked folders, then catches up with changes made while Harmony was closed. The phone's
    /// window and the car's screen both ask for this; it runs once.
    func launch() async {
        let task = launching ?? Task { await catchUp() }
        launching = task
        await task.value
        if !launched { player.measureLoudness() }
        launched = true
    }
    /// Picks up files added to linked folders while Harmony wasn't in use, for example in iCloud Drive.
    /// `wasAway` is false when it only stopped being active, as under Control Center.
    func resume(wasAway: Bool) async {
        // The launch looks at all of this itself, and a scan started before it would keep it from
        // checking songs' tags and covers.
        defer { infoKeeper.start() }
        guard launched else { return await launch() }
        await rescanLinkedFolders()
        // iOS may have removed downloaded songs to free up space while away.
        if wasAway {
            watchDownloads()
            player.measureLoudness()
        }
    }
    /// The phone's or iPad's window has closed. Harmony may go on playing, or show on the car's screen.
    func stopPreparingInfo() { infoKeeper.stop() }
    /// Fetching info has been turned on in Settings.
    func resumePreparingInfo() { infoKeeper.resumeIfIdle() }
    private func catchUp() async {
        await waitUntilLoaded()
        await library?.openLinkedFolders()
        await refreshImportedMetadata()
        await rescanLinkedFolders()
        watchDownloads()
        #if DEBUG
            // Simulators without a working folder picker link a test folder named at launch:
            // `-HarmonyLinkFolder <path>`.
            if let path = UserDefaults.standard.string(forKey: "HarmonyLinkFolder"), linkedFolders.isEmpty {
                await linkFolder(URL(fileURLWithPath: path, isDirectory: true))
            }
        #endif
    }

    func refreshImportedMetadata(force: Bool = false) async {
        await waitUntilLoaded()
        guard !libraryBusy else { return }
        refreshingMetadata = true
        defer { refreshingMetadata = false; Task { await processImports() } }
        guard let result = await library?.refreshImportedMetadata(force: force) else { return }
        if result.changed { await libraryDidChange(refreshPlayerMetadata: true) }
        // The launch-time check stays silent; a requested refresh reports files it couldn't read.
        if force, !result.failures.isEmpty {
            notice = Notice(
                "Couldn’t Refresh \(counted(result.failures.count, "Song"))", Self.list(result.failures))
        }
    }
    func refreshLibraryFromDisk() async {
        await waitUntilLoaded()
        guard !libraryBusy, let library else { return }
        refreshingLibrary = true
        importProgress = "Finding music…"
        defer { refreshingLibrary = false; importProgress = ""; Task { await processImports() } }
        await library.openLinkedFolders()
        var missing: [LocalTrack] = []
        do {
            // Songs deleted from the folder in Files would otherwise only fail when played.
            missing = try await library.removeMissingFiles()
            player.removeFromQueue(Set(missing.map(\.id)))
            syncPlaylists { $0.removeSongs(Set(missing.map(\.id))) }
            let scan = try await library.filesForRefresh()
            var summary = await importBatch(await library.unindexedFiles(scan.files), into: library)
            summary.missing += missing.count
            summary.failures.insert(contentsOf: scan.warnings, at: 0)
            for folder in library.index.folders {
                summary.merge(await syncFolder(folder.id, in: library))
            }
            if summary.changedLibrary { await libraryDidChange() }
            showImportSummary(summary, emptyMessage: "Your library is up to date")
        } catch {
            if !missing.isEmpty { await libraryDidChange() }
            notice = Notice("Couldn’t Refresh Your Library", error)
        }
    }
    /// The latest sort of the library for its pages; an earlier one still running is dropped.
    @ObservationIgnored private var cataloging: Task<Void, Never>?
    /// Sorts the library again after a change, off the main thread, and returns once the pages show it.
    func refreshLibrary() async {
        guard let library else { return }
        libraryRevision += 1
        let index = library.index, order = songOrder, reversed = songSortReversed
        cataloging?.cancel()
        cataloging = Task {
            let catalog = await Task.detached(priority: .userInitiated) {
                LibraryCatalog(index: index, songOrder: order, reversed: reversed)
            }.value
            if !Task.isCancelled { apply(catalog) }
        }
        var current = cataloging
        while let task = current {
            await task.value
            current = cataloging == task ? nil : cataloging
        }
    }
    private func apply(_ catalog: LibraryCatalog) {
        let renames = catalog.renames(since: self.catalog)
        self.catalog = catalog
        if !renames.isEmpty { follow(renames) }
        catalogRevision += 1
        playlistContents = [:]
        songs = catalog.songs
        artists = catalog.artists
        genres = catalog.genres
        recentAlbums = Array(catalog.newestAlbums.prefix(40))
        albums = albumOrder == .newest ? catalog.newestAlbums : catalog.albums
    }
    /// Writes library changes still waiting, for example from a long import, before the app is
    /// suspended. The write runs in the background, so the app asks for time to finish it.
    func saveLibrary() {
        if savingInBackground == .invalid {
            // The handler runs on the main thread when the time runs out.
            savingInBackground = UIApplication.shared.beginBackgroundTask(withName: "Save library") {
                MainActor.assumeIsolated { self.endBackgroundSave() }
            }
        }
        player.flushSession()
        library?.flush()
        Task {
            await player.waitForWrites()
            await library?.waitForWrites()
            await playlistLibrary?.waitForWrites()
            await favoritesWriter.finish()
            endBackgroundSave()
        }
    }
    @ObservationIgnored private var savingInBackground = UIBackgroundTaskIdentifier.invalid
    private func endBackgroundSave() {
        guard savingInBackground != .invalid else { return }
        UIApplication.shared.endBackgroundTask(savingInBackground)
        savingInBackground = .invalid
    }
    /// `refreshPlayerMetadata` is for tag rereads, which can also replace artwork; imports and
    /// removals only add or drop IDs, so cached artwork stays valid.
    private func libraryDidChange(refreshPlayerMetadata: Bool = false) async {
        if refreshPlayerMetadata {
            artwork.clear()
            genreArt.clear()
            appearance.coversChanged()
            coversWithoutKey = []
        }
        await refreshLibrary()
        if refreshPlayerMetadata { player.refreshMetadata(Array(catalog.songsByID.values), newCovers: true) }
        sessionID = UUID()
        if launched { player.measureLoudness() }
        infoKeeper.libraryDidChange()
    }
    /// Where albums and artists went whose names were changed, by their old IDs.
    @ObservationIgnored private var renamed: [String: String] = [:]
    /// Lets favorites and open pages follow albums and artists to their new names.
    private func follow(_ renames: [String: String]) {
        renamed = renamed.mapValues { renames[$0] ?? $0 }.merging(renames) { $1 }
        var followed = favorites
        guard followed.follow(renames) else { return }
        favorites = followed
        saveFavorites()
    }
    /// The song with this ID as the library has it now.
    func song(_ id: String) -> Song? { catalog.songsByID[id] }
    /// The album with this ID as the library has it now, with its songs in disc and track order.
    func album(_ id: String?) -> Album? {
        id.flatMap { catalog.albumsByID[$0] ?? renamed[$0].flatMap { catalog.albumsByID[$0] } }
    }
    func artist(_ id: String?) -> Artist? {
        id.flatMap { catalog.artistsByID[$0] ?? renamed[$0].flatMap { catalog.artistsByID[$0] } }
    }
    /// The page for a song's artist: the library artist with that name, or else the album's artist.
    func artistPage(for song: Song) -> Artist? {
        catalog.artist(named: song.artistName)
            ?? artist(song.artistId)
            ?? song.artistId.map { Artist(id: $0, name: song.albumArtist ?? song.artistName) }
    }
    /// Songs by the artist, album by album in the library's album order.
    func songs(by artist: Artist) -> [Song] {
        albums.filter { $0.artistId == artist.id }.flatMap(\.songs)
    }
    /// Searches off the main thread, since matching every song takes a moment in a large library.
    func search(_ query: String) async -> SearchResults {
        let albums = catalog.albums, artists = artists, songs = songs
        return await Task.detached(priority: .userInitiated) {
            SearchResults.matching(query, albums: albums, artists: artists, songs: songs)
        }.value
    }

    /// The library's names, ready to compare with what Siri heard. Prepared for the first request after a change.
    var musicFinder: Task<MusicFinder, Never> {
        if let finder, finder.revision == catalogRevision, finder.playlists == playlists { return finder.task }
        let songs = songs, albums = catalog.albums, artists = artists, genres = genres, playlists = playlists
        let task = Task.detached(priority: .userInitiated) {
            MusicFinder(songs: songs, albums: albums, artists: artists, genres: genres, playlists: playlists)
        }
        finder = (catalogRevision, playlists, task)
        return task
    }
    @ObservationIgnored private var finder: (revision: Int, playlists: [Playlist], task: Task<MusicFinder, Never>)?
    /// Changes with the songs, albums and artists shown, for pages that work something out from them.
    private(set) var catalogRevision = 0

    /// Opens the page a widget was tapped for. One that's gone just opens Harmony.
    func open(_ link: WidgetLink) async {
        await waitUntilLoaded()
        let page: LibraryPage?
        switch link {
        case .player:
            player.expanded = player.current != nil
            return
        case .album(let id): page = album(id).map(LibraryPage.album)
        case .artist(let id): page = artist(id).map(LibraryPage.artist)
        case .playlist(let id): page = playlist(id).map(LibraryPage.playlist)
        }
        guard let page else { return }
        player.expanded = false
        pageRequest = page
    }

    // MARK: Favorites

    func isFavorite(_ id: String, as kind: Favorites.Kind) -> Bool { favorites.contains(id, as: kind) }
    func toggleFavorite(_ id: String, as kind: Favorites.Kind) {
        favorites.toggle(id, as: kind)
        saveFavorites()
    }
    private func saveFavorites() {
        favoritesWriter.write(priority: .userInitiated) {
            self.favorites
        } onFailure: {
            self.notice = Notice("Couldn’t Save Your Favorites", $0)
        }
    }
    /// Favorites still in the library, most recently starred first.
    var favoriteSongs: [Song] { favorites.songs.reversed().compactMap { catalog.songsByID[$0] } }
    var favoriteAlbums: [Album] { favorites.albums.reversed().compactMap { album($0) } }
    var favoriteArtists: [Artist] { favorites.artists.reversed().compactMap { artist($0) } }
    var favoritePlaylists: [Playlist] { favorites.playlists.reversed().compactMap { playlist($0) } }

    // MARK: Playlists

    func playlist(_ id: String) -> Playlist? { playlists.first { $0.id == id } }
    /// Playlists' songs, looked up once per change: every row and page asks for them each time it's drawn.
    @ObservationIgnored private var playlistContents: [String: PlaylistContents] = [:]
    private struct PlaylistContents {
        let playlist: Playlist
        let entries: [PlaylistEntry]
        let songs: [Song]
    }
    private func contents(of playlist: Playlist) -> PlaylistContents {
        // Read either way, so views asking for a known playlist still notice the library changing.
        let songs = catalog.songsByID
        if let known = playlistContents[playlist.id], known.playlist == playlist { return known }
        let entries = PlaylistCollection.entries(in: playlist, songs: songs)
        let contents = PlaylistContents(playlist: playlist, entries: entries, songs: entries.map(\.song))
        playlistContents[playlist.id] = contents
        return contents
    }
    /// Entries whose songs are still in the library; songs removed elsewhere are hidden.
    func entries(in playlist: Playlist) -> [PlaylistEntry] { contents(of: playlist).entries }
    func songs(in playlist: Playlist) -> [Song] { contents(of: playlist).songs }
    /// Up to four different covers from the most recently added songs, newest first, for a
    /// split cover. Songs sharing an album, or an identical picture, count as one cover.
    func playlistCovers(_ songs: [Song]) -> [String] {
        _ = artworkKeysRevision
        var albums = Set<String>()
        var pictures = Set<String>()
        var covers: [String] = []
        for song in songs.reversed() {
            guard covers.count < 4 else { break }
            guard let cover = song.coverArt else { continue }
            if let album = song.albumId, !albums.insert(album).inserted { continue }
            let key = library?.cachedArtworkKey(cover)
            if key == nil { requestArtworkKey(cover) }
            guard pictures.insert(key ?? cover).inserted else { continue }
            covers.append(cover)
        }
        return covers
    }
    /// Bumped once a batch of cover hashes finishes, so split covers redraw a single time.
    private(set) var artworkKeysRevision = 0
    @ObservationIgnored private var pendingArtworkKeys: Set<String> = []
    /// Covers that couldn't be read. Asking for them again with every redraw, which each answer causes, would
    /// never end.
    @ObservationIgnored private var coversWithoutKey: Set<String> = []
    private func requestArtworkKey(_ id: String) {
        guard let library, !coversWithoutKey.contains(id), pendingArtworkKeys.insert(id).inserted else { return }
        Task {
            if await library.loadArtworkKey(id) == nil { coversWithoutKey.insert(id) }
            pendingArtworkKeys.remove(id)
            if pendingArtworkKeys.isEmpty { artworkKeysRevision += 1 }
        }
    }

    @discardableResult
    func createPlaylist(name: String = PlaylistCollection.defaultName, songs: [Song] = []) -> Playlist? {
        changePlaylists { $0.create(name: name, songIDs: songs.map(\.id)) }
    }
    func renamePlaylist(_ playlist: Playlist, to name: String) {
        changePlaylists { $0.rename(playlist.id, to: name) }
    }
    func deletePlaylist(_ playlist: Playlist) {
        changePlaylists { $0.delete(playlist.id) }
    }
    func addToPlaylist(_ songs: [Song], _ playlist: Playlist) {
        changePlaylists { $0.add(songs.map(\.id), to: playlist.id) }
    }
    /// `offsets` index the visible entries shown for the playlist.
    func removeFromPlaylist(_ playlist: Playlist, at offsets: IndexSet, entries: [PlaylistEntry]) {
        let stored = IndexSet(offsets.compactMap { entries.indices.contains($0) ? entries[$0].position : nil })
        changePlaylists { $0.remove(at: stored, from: playlist.id) }
    }
    func movePlaylistSongs(
        _ playlist: Playlist, from offsets: IndexSet, to destination: Int, entries: [PlaylistEntry]
    ) {
        let move = PlaylistCollection.storedMove(
            from: offsets, to: destination, entries: entries, storedCount: playlist.songIDs.count)
        changePlaylists { $0.move(from: move.offsets, to: move.destination, in: playlist.id) }
    }
    @discardableResult
    private func changePlaylists<Result>(_ change: (inout PlaylistCollection) -> Result) -> Result? {
        guard let playlistLibrary else {
            notice = Notice("Playlists Unavailable", "Close Harmony and open it again.")
            return nil
        }
        let result = playlistLibrary.update(change) {
            self.notice = Notice("Couldn’t Save Your Playlists", $0)
        }
        playlists = playlistLibrary.collection.playlists
        return result
    }
    /// Keeps playlists in step with library removals. Saves only when something changed, and never
    /// overwrites a playlist file that couldn't be read.
    private func syncPlaylists(_ change: (inout PlaylistCollection) -> Bool) {
        guard let playlistLibrary, playlistLibrary.loadError == nil else { return }
        var probe = playlistLibrary.collection
        guard change(&probe) else { return }
        changePlaylists { _ = change(&$0) }
    }

    // MARK: Imports

    func importFiles(_ urls: [URL]) async {
        pendingImports.append(.files(urls))
        await processImports()
    }
    private func processImports() async {
        await waitUntilLoaded()
        guard !libraryBusy, !pendingImports.isEmpty, let library else { return }
        importing = true
        let slow = Task {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            scanIsSlow = true
        }
        defer {
            slow.cancel()
            scanIsSlow = false
            importing = false
            importShowsProgress = false
            importProgress = ""
            // More may have been asked for while the pages were updated.
            if !pendingImports.isEmpty { Task { await processImports() } }
        }
        var summary = ImportSummary()
        var requested = false
        var emptyMessage = "No songs selected"
        while !pendingImports.isEmpty {
            let selection = pendingImports.removeFirst()
            if case .sync(_, quiet: true) = selection {
                importShowsProgress = false
            } else {
                requested = true
                importShowsProgress = true
            }
            switch selection {
            case .files(let urls): summary.merge(await importBatch(urls, into: library))
            case .link(let url, let replacing):
                // An already linked folder is recognised by its open URL.
                await library.openLinkedFolders()
                do {
                    let folder = try library.link(url, replacing: replacing)
                    emptyMessage = "“\(folder.name)” is up to date"
                    summary.merge(await syncFolder(folder.id, in: library))
                } catch {
                    summary.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            case .sync(let id, _): summary.merge(await syncFolder(id, in: library))
            }
        }
        // Launch-time rescans that found nothing stay out of the way.
        guard requested || summary.changedLibrary else { return }
        await libraryDidChange()
        if requested { showImportSummary(summary, emptyMessage: emptyMessage) }
    }
    /// Says what changed. Only what didn't work, or needs waiting for, asks for a tap.
    private func showImportSummary(_ summary: ImportSummary, emptyMessage: String) {
        var parts: [String] = []
        if summary.added > 0 { parts.append("Added \(counted(summary.added, "song"))") }
        if summary.moved > 0 { parts.append("Updated \(counted(summary.moved, "moved song"))") }
        if summary.missing > 0 { parts.append("Removed \(counted(summary.missing, "missing song"))") }
        if summary.removedCopies > 0 {
            parts.append("Removed \(counted(summary.removedCopies, "identical copy", "identical copies"))")
        }
        if summary.duplicates > 0 { parts.append("Skipped \(counted(summary.duplicates, "duplicate"))") }
        guard !summary.failures.isEmpty || summary.downloading > 0 else {
            return confirm(parts.isEmpty ? emptyMessage : parts.joined(separator: " · "), symbol: "checkmark")
        }
        var message = parts.map { $0 + "." }
        if summary.downloading > 0 {
            let songs = counted(summary.downloading, "song is", "songs are")
            message.append("\(songs) still downloading from iCloud. Open Harmony again later to add them.")
        }
        guard !summary.failures.isEmpty else {
            notice = Notice("Library Updated", message.joined(separator: " "))
            return
        }
        notice = Notice(
            "\(counted(summary.failures.count, "Item")) Couldn’t Be Added",
            [message.joined(separator: " "), Self.list(summary.failures)].filter { !$0.isEmpty }
                .joined(separator: "\n\n"))
    }
    private static func list(_ failures: [String]) -> String {
        let more = failures.count - 5
        return (failures.prefix(5) + (more > 0 ? ["And \(more.formatted()) more."] : [])).joined(separator: "\n\n")
    }
    private func importBatch(_ urls: [URL], into library: LocalMusicLibrary) async -> ImportSummary {
        var summary = ImportSummary()
        importProgress = "Checking existing songs…"
        do { summary.failures += try await library.refreshFingerprints() } catch {
            summary.failures.append("Couldn’t check existing songs: \(error.localizedDescription)")
            return summary
        }
        if !urls.isEmpty { importProgress = "Importing 1 of \(urls.count.formatted())…" }
        await library.importFiles(urls) { position, result in
            switch result {
            case .success(.added): summary.added += 1
            case .success(.duplicate): summary.duplicates += 1
            case .success(.removedCopy): summary.removedCopies += 1
            case .failure(let error):
                summary.failures.append("\(urls[position].lastPathComponent): \(error.localizedDescription)")
            }
            if position + 1 < urls.count {
                importProgress = "Importing \((position + 2).formatted()) of \(urls.count.formatted())…"
            }
        }
        // Songs are added with batched saves; write the rest now.
        library.flush()
        LibraryLocations.removeEmptyInbox()
        return summary
    }

    // MARK: Linked folders

    /// Linked folders, refreshed with the library.
    var linkedFolders: [LinkedFolder] {
        _ = libraryRevision
        return library?.index.folders ?? []
    }
    func downloadsLeft(inFolder id: String) -> Int { notDownloaded[id]?.count ?? 0 }
    /// Whether a song's file is on the device, so it can play. Linked iCloud songs may not be yet.
    func isDownloaded(_ id: String) -> Bool { !notDownloaded.values.contains { $0.contains(id) } }
    func songCount(inFolder id: String) -> Int {
        _ = libraryRevision
        return library?.index.songCount(inFolder: id) ?? 0
    }
    /// What the folder at `path` inside a linked folder holds, for browsing it. Sorting the names of a
    /// large folder takes a while, so it's done off the main thread.
    func folderListing(_ id: String, at path: String) async -> FolderListing {
        guard let index = library?.index else { return FolderListing(files: [], at: path) }
        return await Task.detached(priority: .userInitiated) {
            FolderListing(files: index.tracks(inFolder: id).map { (id: $0.id, path: $0.filename) }, at: path)
        }.value
    }
    func songIDs(inFolder id: String) -> [String] { library?.index.tracks(inFolder: id).map(\.id) ?? [] }
    func songs(withIDs ids: [String]) -> [Song] { ids.compactMap { catalog.songsByID[$0] } }
    func isFolderAvailable(_ id: String) -> Bool {
        _ = libraryRevision
        return library?.isAvailable(id) ?? false
    }
    func linkFolder(_ url: URL) async {
        pendingImports.append(.link(url, replacing: reconnectingFolderID))
        reconnectingFolderID = nil
        await processImports()
    }
    func rescanFolder(_ id: String) async {
        await waitUntilLoaded()
        await library?.openLinkedFolders()
        pendingImports.append(.sync(id, quiet: false))
        await processImports()
    }
    /// Picks up changes made in Files while Harmony was away. Folders scanned within the last
    /// `minimumInterval` are skipped, so returning to the app often stays cheap.
    func rescanLinkedFolders(minimumInterval: TimeInterval = 120) async {
        await waitUntilLoaded()
        guard let library else { return }
        await library.openLinkedFolders()
        let queued = pendingImports.contains {
            if case .sync = $0 { return true }
            return false
        }
        guard !queued else { return }
        let due = library.index.folders.filter {
            library.isAvailable($0.id) && Date().timeIntervalSince($0.lastScan ?? .distantPast) > minimumInterval
        }
        guard !due.isEmpty else { return }
        pendingImports += due.map { .sync($0.id, quiet: true) }
        await processImports()
    }
    func unlinkFolder(_ id: String) {
        guard !libraryBusy else { notice = .busy; return }
        guard let library else { return }
        do {
            let removed = Set(try library.unlink(id).map(\.id))
            player.removeFromQueue(removed)
            // Playlists keep these songs, hidden until the folder is linked again (see RetiredTrack).
            Task { await libraryDidChange() }
        } catch { notice = Notice("Couldn’t Unlink the Folder", error) }
    }
    func showHiddenSongs(inFolder id: String) async {
        guard !libraryBusy else { notice = .busy; return }
        do { try library?.showHidden(in: id) } catch {
            notice = Notice("Couldn’t Show Removed Songs", error)
            return
        }
        await rescanFolder(id)
    }
    private func syncFolder(_ id: String, in library: LocalMusicLibrary) async -> ImportSummary {
        var summary = ImportSummary()
        do {
            let result = try await library.syncFolder(id) { self.importProgress = $0 }
            let removed = Set(result.removed.map(\.id))
            player.removeFromQueue(removed)
            syncPlaylists { $0.removeSongs(removed) }
            summary.added = result.added
            summary.duplicates = result.duplicates
            summary.moved = result.moved
            summary.missing = result.removed.count
            summary.downloading = result.downloading
            summary.failures = result.failures
            // Songs iOS removed to free up space come back, so they play without waiting.
            let left = await library.downloadMissing(inFolder: id)
            if notDownloaded[id] ?? [] != left { notDownloaded[id] = left }
            downloadsChecked[id] = Date()
            watchDownloads()
        } catch {
            summary.failures = [error.localizedDescription]
        }
        return summary
    }

    /// The IDs of linked songs not on the device yet, by folder. They can't be played or queued
    /// until they are.
    private(set) var notDownloaded: [String: Set<String>] = [:]
    private var downloadWatch: Task<Void, Never>?
    /// When every song of a folder was last checked.
    @ObservationIgnored private var downloadsChecked: [String: Date] = [:]

    /// Asks again for linked songs that aren't on the device, looking at every song or only at the
    /// ones known to be missing. Returns how many are left.
    private func refreshDownloads(all: Bool) async -> Int {
        guard let library else { return 0 }
        let folders = library.index.folders
        for folder in folders where library.isAvailable(folder.id) {
            // Asking iCloud about thousands of songs takes seconds, so a rescan's own check a moment ago will do.
            let recent = Date().timeIntervalSince(downloadsChecked[folder.id] ?? .distantPast) < 60
            let known = all && !recent ? nil : notDownloaded[folder.id] ?? []
            if known?.isEmpty == true { continue }
            let left = await library.downloadMissing(inFolder: folder.id, only: known)
            guard !Task.isCancelled else { return 0 }
            if known == nil { downloadsChecked[folder.id] = Date() }
            if notDownloaded[folder.id] ?? [] != left { notDownloaded[folder.id] = left }
        }
        let linked = Set(folders.map(\.id))
        for id in notDownloaded.keys where !linked.contains(id) { notDownloaded[id] = nil }
        return notDownloaded.values.reduce(0) { $0 + $1.count }
    }

    /// Keeps checking until every linked song is on the device: every two seconds while songs keep
    /// arriving, then less and less often, for example without a connection or free space.
    func watchDownloads() {
        downloadWatch?.cancel()
        downloadWatch = Task {
            var left = await refreshDownloads(all: true)
            var wait = 2.0
            while left > 0, (try? await Task.sleep(for: .seconds(wait))) != nil {
                let now = await refreshDownloads(all: false)
                wait = now < left ? 2 : min(60, wait * 1.5)
                left = now
            }
        }
    }

    // MARK: Duplicates

    /// Returns false when another library operation is running and the scan didn't start.
    @discardableResult func scanDuplicates() async -> Bool {
        await waitUntilLoaded()
        guard !libraryBusy, let library else { return false }
        reviewingDuplicates = true
        duplicateResult = nil
        duplicateScanFailed = false
        duplicateWarnings = []
        defer { reviewingDuplicates = false; Task { await processImports() } }
        // Linked songs can only be checked once their folders are open.
        await library.openLinkedFolders()
        do {
            duplicateWarnings = try await library.refreshFingerprints { checked, total in
                self.duplicateProgress = "Checked \(checked.formatted()) of \(counted(total, "song"))"
            }
            await findDuplicates(in: library)
        } catch { duplicateWarnings = [error.localizedDescription]; duplicateScanFailed = true }
        return true
    }
    private func findDuplicates(in library: LocalMusicLibrary) async {
        let index = library.index
        (duplicateGroups, similarGroups) = await Task.detached(priority: .userInitiated) {
            (index.duplicateGroups, index.similarGroups)
        }.value
    }
    /// A nil selection removes every duplicate after a fresh scan, keeping the oldest copy.
    func removeDuplicates(_ ids: Set<String>? = nil) async {
        await waitUntilLoaded()
        guard !libraryBusy, let library, ids?.isEmpty != true else { return }
        reviewingDuplicates = true
        removingDuplicates = true
        duplicateResult = nil
        duplicateScanFailed = false
        defer { reviewingDuplicates = false; removingDuplicates = false; Task { await processImports() } }
        await library.openLinkedFolders()
        do {
            duplicateWarnings = try await library.refreshFingerprints { checked, total in
                self.duplicateProgress = "Checked \(checked.formatted()) of \(counted(total, "song"))"
            }
            // "Remove all" only touches identical files; similar ones need the user's choice.
            await findDuplicates(in: library)
            let currentGroups = duplicateGroups + (ids == nil ? [] : similarGroups)
            var removed = 0
            var removedBytes: Int64 = 0
            for group in currentGroups {
                // A copy can be in both kinds of group; skip any already removed.
                let group = group.filter { library.track($0.id) != nil }
                let chosen =
                    ids.map { selection in group.filter { selection.contains($0.id) } }
                    ?? Array(group.dropFirst())
                guard !chosen.isEmpty, chosen.count < group.count else { continue }
                let chosenIDs = Set(chosen.map(\.id))
                // The group always keeps at least one copy; queued copies switch to it seamlessly.
                guard let kept = group.first(where: { !chosenIDs.contains($0.id) }) else { continue }
                for track in chosen {
                    do {
                        try library.remove(track.id)
                        player.removeFromQueue([], replacements: [track.id: kept.song])
                        syncPlaylists { $0.replaceSong(track.id, with: kept.id) }
                        removed += 1
                        // Linked songs are only hidden, so they free no space.
                        if track.folderID == nil { removedBytes += track.fingerprint?.size ?? 0 }
                    } catch { duplicateWarnings.append("\(track.song.title): \(error.localizedDescription)") }
                    duplicateProgress = "Removed \(counted(removed, "copy", "copies"))"
                    await Task.yield()
                }
            }
            await findDuplicates(in: library)
            if removed > 0 { await libraryDidChange() }
            duplicateResult =
                removed == 0
                ? "No copies were removed. Your library may have changed."
                : "Removed \(counted(removed, "duplicate")) · \(ByteCountFormatter.string(fromByteCount: removedBytes, countStyle: .file)) freed"
        } catch { duplicateWarnings = [error.localizedDescription]; duplicateScanFailed = true }
    }

    // MARK: Songs

    /// The indexed track for `id`. Reading it updates views when the library changes.
    func track(_ id: String) -> LocalTrack? {
        _ = libraryRevision
        return library?.track(id)
    }
    /// Saves edited tags. Open pages stay put, so the session (and navigation) isn't reset.
    func editTrack(_ id: String, fields: TrackFields) -> Bool {
        guard !libraryBusy else { notice = .busy; return false }
        do {
            try library?.edit(id, fields: fields)
            Task {
                await refreshLibrary()
                player.refreshMetadata(songs)
                infoKeeper.libraryDidChange()
            }
            return true
        } catch {
            notice = Notice("Couldn’t Save Your Changes", error)
            return false
        }
    }
    /// What "Remove from Harmony" does to this song's file, for the confirmation.
    func removalMessage(for song: Song) -> String {
        guard let folderID = track(song.id)?.folderID else {
            return "Its file is deleted from Harmony’s music folder."
        }
        let name = library?.index.folder(folderID)?.name ?? "its folder"
        return "The file stays in “\(name)”. To bring it back, touch and hold the folder in Browse."
    }
    func removeSong(_ song: Song) {
        guard !libraryBusy else { notice = .busy; return }
        do {
            try library?.remove(song.id)
            player.removeFromQueue([song.id])
            syncPlaylists { $0.removeSongs([song.id]) }
            Task { await libraryDidChange() }
        } catch { notice = Notice("Couldn’t Remove the Song", error) }
    }
}

/// "1 song", "1,204 songs": a count with its noun.
func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural ?? singular + "s")"
}
