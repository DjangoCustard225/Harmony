#if SIRI
    import HarmonyCore
    import Intents
    import Observation
    import SwiftUI

    /// Tells Siri which names to listen for and what gets played, so it hears them right and learns to pick
    /// Harmony. It stays on the device.
    @MainActor
    final class SiriSetup {
        static let shared = SiriSetup()
        private var store: AppStore { .shared }
        private var updating: Task<Void, Never>?

        func start() {
            store.player.onPlay = { Self.donate($0, playing: $1) }
            observeLibrary()
        }

        private func observeLibrary() {
            withObservationTracking {
                _ = (store.artists, store.playlists, store.isLibraryLoaded)
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.update()
                    self?.observeLibrary()
                }
            }
        }

        /// Shortly after a change, so a burst of them is passed on once.
        func update() {
            updating?.cancel()
            updating = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, store.isLibraryLoaded else { return }
                let playlists = store.playlists.reversed().map(\.name), count = store.songs.count
                // Siri listens for the first names most.
                let artists = store.artists.sorted { $0.albums.count > $1.albums.count }.prefix(1000).map(\.name)
                await Self.publish(playlists: playlists, artists: artists, songs: count)
            }
        }

        @concurrent private static func publish(playlists: [String], artists: [String], songs: Int) async {
            let context = INMediaUserContext()
            context.numberOfLibraryItems = songs
            context.becomeCurrent()
            guard INPreferences.siriAuthorizationStatus() == .authorized else { return }
            let vocabulary = INVocabulary.shared()
            vocabulary.setVocabularyStrings(NSOrderedSet(array: playlists), of: .mediaPlaylistTitle)
            vocabulary.setVocabularyStrings(NSOrderedSet(array: artists), of: .mediaMusicArtistName)
        }

        private static func donate(_ songs: [Song], playing song: Song) {
            let isAlbum = songs.count > 1 && song.albumId != nil && songs.allSatisfy { $0.albumId == song.albumId }
            let album = isAlbum ? AppStore.shared.album(song.albumId).map(MusicMatch.album) : nil
            let intent = INPlayMediaIntent(
                mediaItems: [MusicMatch.song(song).mediaItem], mediaContainer: album?.mediaItem, playShuffled: nil,
                playbackRepeatMode: .unknown, resumePlayback: nil, playbackQueueLocation: .now, playbackSpeed: nil,
                mediaSearch: nil)
            INInteraction(intent: intent, response: nil).donate()
        }
    }

    /// Lets Siri use Harmony, and says what it can do.
    struct SiriSettings: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.openURL) private var openURL
        @State private var status = INPreferences.siriAuthorizationStatus()

        var body: some View {
            Section {
                if status == .authorized {
                    LabeledContent {
                        Text("On")
                    } label: {
                        Label("Use with Siri", systemImage: "waveform")
                    }
                } else {
                    Button("Use with Siri", systemImage: "waveform") {
                        if status == .notDetermined {
                            INPreferences.requestSiriAuthorization { status in
                                Task { @MainActor in
                                    self.status = status
                                    SiriSetup.shared.update()
                                }
                            }
                        } else if let settings = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settings)
                        }
                    }
                }
            } header: {
                Text("Siri")
            } footer: {
                Text("Say “Play Coldplay in Harmony”, or “Add this song to my Road Trip playlist in Harmony”.")
            }
            .listRowBackground(theme.surface)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                status = INPreferences.siriAuthorizationStatus()
            }
        }
    }
#endif
