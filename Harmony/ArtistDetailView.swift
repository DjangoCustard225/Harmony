import HarmonyCore
import SwiftUI

struct ArtistDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("artistDetailsEnabled") private var fetchesInfo = true
    let artist: Artist
    @State private var showsAbout = false
    @State private var showingInfo = false
    @State private var infoLoading = true
    @State private var chartsLoading = true
    @State private var catalog: Catalog?

    /// What the page lists, gathered off the main thread: albums the artist only appears on are found
    /// song by song, and rankings are matched to the library by name.
    private struct Catalog: Sendable {
        let shelves: Discography
        /// Whether a ranking was there to match.
        let ranked: Bool
        let topSongs: [Song]
        let related: [Artist]
    }

    /// The artist's own albums show with the page's first frame.
    private var shelves: Discography {
        catalog?.shelves ?? Discography(of: artist, in: store.albums.filter { $0.artistId == artist.id })
    }
    private var charts: ArtistCharts? { fetchesInfo ? store.artistProfiles.cachedCharts(artist) : nil }

    var body: some View {
        let shelves = shelves, charts = charts
        let ranked = catalog.flatMap { $0.ranked == (charts != nil) ? $0 : nil }
        let topSongs = ranked?.topSongs ?? charts?.songs(in: shelves.songs) ?? []
        let related = ranked?.related ?? []
        let loading = fetchesInfo && chartsLoading && charts == nil
        ArtworkPage(cover: .artist(artist)) { alignment in
            header(alignment, topSongs: topSongs, shelves: shelves)
        } content: {
            VStack(alignment: .leading, spacing: 34) {
                VStack(alignment: .leading, spacing: 24) {
                    if let latest = shelves.latest, shelves.own.count > 1 { LatestRelease(album: latest) }
                    if loading && !shelves.songs.isEmpty || !topSongs.isEmpty {
                        TopSongs(songs: topSongs, loading: loading)
                    }
                }
                if shelves.own.isEmpty && shelves.appearsOn.isEmpty {
                    ContentUnavailableView("No albums available", systemImage: "square.stack")
                }
                AlbumShelf(title: "Albums", albums: shelves.albums)
                AlbumShelf(title: "Singles & EPs", albums: shelves.singles)
                AlbumShelf(title: "Compilations", albums: shelves.compilations)
                AlbumShelf(title: "Appears On", albums: shelves.appearsOn, showsArtist: true)
                if !related.isEmpty { SimilarArtists(artists: related) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let songs = shelves.own.flatMap(\.songs)
                    SongCollectionActions(songs: songs)
                    FavoriteButton(id: artist.id, kind: .artist)
                    Button("Artist Info", systemImage: "info.circle") { showingInfo = true }.disabled(songs.isEmpty)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.primary)
                }.accessibilityLabel("Artist actions")
            }
        }
        .sheet(isPresented: $showsAbout) {
            aboutSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingInfo) {
            CollectionInfoView(
                title: artist.name, songs: shelves.own.flatMap(\.songs),
                details: [
                    ("Albums", String(shelves.own.count)),
                    ("Genres", Set(shelves.own.compactMap(\.genre)).sorted().joined(separator: ", ")),
                ])
        }
        .task(id: "\(store.sessionID):\(artist.id):\(charts != nil)") {
            let value = await Self.catalog(of: artist, albums: store.albums, artists: store.artists, charts: charts)
            if !Task.isCancelled { catalog = value }
        }
        .task(id: "\(artist.id):\(fetchesInfo)") {
            guard fetchesInfo else { return }
            async let info: Void = loadInfo()
            async let charts: Void = loadCharts()
            _ = await (info, charts)
        }
    }

    @concurrent private static func catalog(
        of artist: Artist, albums: [Album], artists: [Artist], charts: ArtistCharts?
    ) async -> Catalog {
        let shelves = Discography(of: artist, in: albums)
        return Catalog(
            shelves: shelves, ranked: charts != nil, topSongs: charts?.songs(in: shelves.songs) ?? [],
            related: charts?.similar(in: artists).filter { $0.id != artist.id } ?? [])
    }

    // MARK: Heading

    private func header(_ alignment: HorizontalAlignment, topSongs: [Song], shelves: Discography) -> some View {
        VStack(alignment: alignment, spacing: 13) {
            Text(artist.name).font(.largeTitle.weight(.bold)).lineLimit(3).minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .shadow(color: theme.background.opacity(0.5), radius: 10)
                .collectionHeading(alignment)
            GlassEffectContainer {
                HStack(spacing: 24) {
                    Button {
                        showsAbout = true
                    } label: {
                        GlassCircle(symbol: "info", side: 48)
                    }
                    .accessibilityLabel("About \(artist.name)")
                    playButton(topSongs, shelves: shelves)
                    FavoriteToggle(id: artist.id, kind: .artist) {
                        // Fainter until it's a favorite.
                        GlassCircle(symbol: $0, side: 48, faint: $0 == "star")
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    /// White on dark pages, black on light ones.
    private func playButton(_ topSongs: [Song], shelves: Discography) -> some View {
        // The top songs, or everything by the artist when there's no ranking.
        let songs = topSongs.isEmpty ? shelves.own.flatMap(\.songs) : topSongs
        let playable = songs.contains { store.isDownloaded($0.id) }
        let light = colorScheme == .light
        let empty = !playable
        return Button {
            store.player.play(songs)
        } label: {
            Image(systemName: "play.fill").font(.system(size: 35)).foregroundStyle(
                (light ? Color.white : .black).opacity(empty ? 0.6 : 1)
            )
            // A triangle looks centred slightly to the right.
            .offset(x: 2)
            .frame(width: 72, height: 72).contentShape(.circle)
            .glassEffect(
                .regular.tint((light ? Color.black : .white).opacity(empty ? 0.35 : 1)).interactive(!empty), in: .circle
            )
        }
        .disabled(empty)
        .accessibilityLabel("Play \(artist.name)")
        .accessibilityHint(topSongs.isEmpty ? "Plays all albums, the newest first" : "Plays the top songs")
    }

    // MARK: About

    private var aboutSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(artist.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                aboutText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @ViewBuilder private var aboutText: some View {
        if !fetchesInfo {
            Text("Turn on Fetch Artist Info in Settings for artist details.").foregroundStyle(theme.secondary)
        } else if let profile = store.artistProfiles.cached(artist), let biography = profile.biography {
            Text(verbatim: biography).font(.body).lineSpacing(5).textSelection(.enabled)
            if let credit = profile.biographyCredit {
                Text("From \(credit.name)").font(.footnote).foregroundStyle(theme.secondary)
            }
        } else if infoLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading artist details…").foregroundStyle(theme.secondary)
            }
        } else if store.artistProfiles.error(artist) != nil {
            HStack {
                Text("Artist details couldn’t load.").foregroundStyle(theme.secondary)
                Spacer()
                Button("Retry") { Task { await loadInfo(force: true) } }.fontWeight(.semibold)
            }
        } else {
            Text("No artist description available.").foregroundStyle(theme.secondary)
        }
    }

    // MARK: Loading

    private func loadInfo(force: Bool = false) async {
        infoLoading = true
        _ = await store.artistProfiles.load(artist, force: force)
        infoLoading = false
    }

    private func loadCharts() async {
        chartsLoading = true
        await store.artistProfiles.loadCharts(artist)
        chartsLoading = false
    }
}
