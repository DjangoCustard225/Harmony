#if SIRI
    import AppIntents
    import HarmonyCore
    import MediaIntents
    import MediaPlayer

    // The same requests as in SiriRequests.swift for the Siri of iOS 27, which knows them by Apple's audio schemas.
    // It asks `AudioSearchQuery` what the words mean, then runs one of the actions with the answer. IDs are those of
    // `MusicMatch`.

    @AppEntity(schema: .audio.artist)
    struct ArtistEntity {
        static let defaultQuery = ArtistQuery()
        let id: String
        var name: String

        init(id: String, name: String) {
            self.id = id
            self.name = name
        }

        var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

        struct ArtistQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
                await SiriEntities.find(identifiers) { if case .artist(let artist) = $0 { artist } else { nil } }
            }
            func entities(matching string: String) async throws -> [ArtistEntity] {
                await SiriEntities.search(string, for: .artist) {
                    if case .artist(let artist) = $0 { artist } else { nil }
                }
            }
        }
    }

    @AppEntity(schema: .audio.album)
    struct AlbumEntity {
        static let defaultQuery = AlbumQuery()
        let id: String
        var title: String
        var artistName: String
        var artists: [ArtistEntity]
        var universalProductCode: String?

        init(id: String, title: String, artistName: String, artists: [ArtistEntity]) {
            self.id = id
            self.title = title
            self.artistName = artistName
            self.artists = artists
        }

        var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
        }

        struct AlbumQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
                await SiriEntities.find(identifiers) { if case .album(let album) = $0 { album } else { nil } }
            }
            func entities(matching string: String) async throws -> [AlbumEntity] {
                await SiriEntities.search(string, for: .album) { if case .album(let album) = $0 { album } else { nil } }
            }
        }
    }

    @AppEntity(schema: .audio.song)
    struct SongEntity {
        static let defaultQuery = SongQuery()
        let id: String
        var title: String
        var artistName: String
        var composerName: String?
        var albumTitle: String?
        var artists: [ArtistEntity]
        var album: AlbumEntity?
        var composers: [ArtistEntity]
        var internationalStandardRecordingCode: String?

        init(id: String, title: String, artistName: String, albumTitle: String?, artists: [ArtistEntity]) {
            self.id = id
            self.title = title
            self.artistName = artistName
            self.albumTitle = albumTitle
            self.artists = artists
            composers = []
        }

        var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
        }

        struct SongQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [SongEntity] {
                await SiriEntities.find(identifiers) { if case .song(let song) = $0 { song } else { nil } }
            }
            func entities(matching string: String) async throws -> [SongEntity] {
                await SiriEntities.search(string, for: .song) { if case .song(let song) = $0 { song } else { nil } }
            }
        }
    }

    /// A playlist, and also Favorites, a genre or the whole library.
    @AppEntity(schema: .audio.playlist)
    struct PlaylistEntity {
        static let defaultQuery = PlaylistQuery()
        let id: String
        var title: String
        var owner: PlaylistOwner?
        var createdByMe: Bool?
        var curatedForMe: Bool?

        init(id: String, title: String) {
            self.id = id
            self.title = title
            createdByMe = true
        }

        var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

        struct PlaylistQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
                await SiriEntities.find(identifiers) { if case .playlist(let playlist) = $0 { playlist } else { nil } }
            }
            func entities(matching string: String) async throws -> [PlaylistEntity] {
                await SiriEntities.search(string, for: .playlist) {
                    if case .playlist(let playlist) = $0 { playlist } else { nil }
                }
            }
            func suggestedEntities() async throws -> [PlaylistEntity] {
                await AppStore.shared.waitUntilLoaded()
                return await AppStore.shared.playlists.map {
                    PlaylistEntity(id: MusicMatch.playlist($0).id, title: $0.name)
                }
            }
        }
    }

    @UnionValue
    enum PlaylistOwner {
        case person(IntentPerson)
        case name(String)
    }

    @AppEntity(schema: .audio.warmupAudioQueueResult)
    struct WarmupAudioQueueResult {
        static let defaultQuery = WarmupQuery()
        let id: String
        var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Queue") }

        /// Harmony has nothing to warm up.
        struct WarmupQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [WarmupAudioQueueResult] { [] }
            func entities(matching string: String) async throws -> [WarmupAudioQueueResult] { [] }
        }
    }

    @UnionValue
    enum AudioItem {
        case song(SongEntity)
        case album(AlbumEntity)
        case artist(ArtistEntity)
        case playlist(PlaylistEntity)

        var id: String {
            switch self {
            case .song(let entity): entity.id
            case .album(let entity): entity.id
            case .artist(let entity): entity.id
            case .playlist(let entity): entity.id
            }
        }
    }

    @AppEnum(schema: .audio.playbackAttributes)
    enum PlaybackAttributes: String {
        case shuffle
        case `repeat`
        static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
            .shuffle: "Shuffle", .repeat: "Repeat",
        ]
    }

    @AppEnum(schema: .audio.queueInsertionLocation)
    enum QueueInsertionLocation: String {
        case next
        case tail
        static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
            .next: "Play Next", .tail: "Play Last",
        ]
    }

    @AppEnum(schema: .audio.affinityState)
    enum AffinityState: String {
        case like
        case dislike
        case unset
        static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
            .like: "Like", .dislike: "Dislike", .unset: "Unset",
        ]
    }

    // MARK: Finding

    /// Siri asks this what the words of a request mean.
    struct AudioSearchQuery: IntentValueQuery {
        func values(for search: AudioSearch) async throws -> [AudioItem] {
            switch search.criteria {
            case .unspecified: await [SiriEntities.item(.anything)]
            case .searchQuery(let words): await AppStore.shared.matches(for: words).asyncMap(SiriEntities.item)
            case .url: []
            @unknown default: []
            }
        }
    }

    extension Array {
        fileprivate func asyncMap<Value>(_ transform: (Element) async -> Value) async -> [Value] {
            var values: [Value] = []
            for element in self { values.append(await transform(element)) }
            return values
        }
    }

    @MainActor
    enum SiriEntities {
        static func artist(_ artist: Artist) -> ArtistEntity {
            ArtistEntity(id: MusicMatch.artist(artist).id, name: artist.name)
        }

        static func item(_ match: MusicMatch) -> AudioItem {
            let store = AppStore.shared
            switch match {
            case .song(let song):
                return .song(
                    SongEntity(
                        id: match.id, title: song.title, artistName: song.artistName, albumTitle: song.album,
                        artists: store.artistPage(for: song).map { [artist($0)] } ?? []))
            case .album(let album):
                return .album(
                    AlbumEntity(
                        id: match.id, title: album.name, artistName: album.artistName,
                        artists: store.artist(album.artistId).map { [artist($0)] } ?? []))
            case .artist(let match): return .artist(artist(match))
            case .playlist, .genre, .favorites, .everything, .anything:
                return .playlist(PlaylistEntity(id: match.id, title: match.title))
            }
        }

        static func find<Entity>(_ ids: [String], as kind: (AudioItem) -> Entity?) async -> [Entity] {
            var entities: [Entity] = []
            for id in ids {
                if let match = await AppStore.shared.match(id), let entity = kind(item(match)) {
                    entities.append(entity)
                }
            }
            return entities
        }

        /// What a name means where only one kind of thing fits, such as the playlist to add a song to.
        static func search<Entity>(
            _ name: String, for kind: MusicRequest.Kind, as entity: (AudioItem) -> Entity?
        ) async -> [Entity] {
            await AppStore.shared.matches(for: MusicRequest(kind: kind, name: name)).compactMap { entity(item($0)) }
        }

        /// What "this song", "this album" and "this artist" mean while a song plays.
        static func playing(_ song: Song) -> [MPAppEntityIdentifier] {
            let store = AppStore.shared
            var identifiers = [EntityIdentifier(for: SongEntity.self, identifier: MusicMatch.song(song).id)]
            if let album = store.album(song.albumId) {
                identifiers.append(EntityIdentifier(for: AlbumEntity.self, identifier: MusicMatch.album(album).id))
            }
            if let artist = store.artistPage(for: song) {
                identifiers.append(EntityIdentifier(for: ArtistEntity.self, identifier: MusicMatch.artist(artist).id))
            }
            return identifiers.compactMap { MPAppEntityIdentifier(entityIdentifier: $0) }
        }
    }

    // MARK: Doing

    enum SiriError: Error, CustomLocalizedStringResourceConvertible {
        case notFound, notDownloaded, failed
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .notFound: "That isn’t in your Harmony library."
            case .notDownloaded: "That’s still downloading from iCloud."
            case .failed: "Harmony couldn’t play that."
            }
        }
    }

    @AppIntent(schema: .audio.playAudio)
    struct PlayAudioIntent: AudioPlaybackIntent {
        var audioEntity: AudioItem
        var playbackAttributes: Set<PlaybackAttributes>
        var warmupAudioQueueResult: WarmupAudioQueueResult?
        var queueLocation: QueueInsertionLocation?

        func perform() async throws -> some IntentResult {
            guard let match = await AppStore.shared.match(audioEntity.id) else { throw SiriError.notFound }
            let repeating: RepeatMode? =
                if !playbackAttributes.contains(.repeat) { nil } else if case .song = match { .one } else { .all }
            let place: AppStore.QueuePlace =
                switch queueLocation {
                case .next: .next
                case .tail: .last
                case nil: .now
                }
            let outcome = await AppStore.shared.play(
                match, shuffled: playbackAttributes.contains(.shuffle), repeating: repeating, at: place)
            switch outcome {
            case .playing: return .result()
            case .notDownloaded: throw SiriError.notDownloaded
            case .failed: throw SiriError.failed
            }
        }
    }

    @AppIntent(schema: .audio.addToPlaylist)
    struct AddAudioToPlaylistIntent {
        var audioEntity: AudioItem
        var playlist: PlaylistEntity

        func perform() async throws -> some IntentResult {
            let store = await AppStore.shared
            guard let match = await store.match(audioEntity.id),
                case .playlist(let playlist) = await store.match(playlist.id)
            else { throw SiriError.notFound }
            await store.addToPlaylist(store.songs(in: match), playlist)
            return .result()
        }
    }

    @AppIntent(schema: .audio.updateAudioAffinity)
    struct UpdateAudioAffinityIntent {
        var affinityState: AffinityState
        var target: AudioItem

        func perform() async throws -> some IntentResult {
            guard let match = await AppStore.shared.match(target.id),
                await AppStore.shared.setFavorite(match, affinityState == .like)
            else { throw SiriError.notFound }
            return .result()
        }
    }
#endif
