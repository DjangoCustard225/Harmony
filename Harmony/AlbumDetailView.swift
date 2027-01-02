import SwiftUI
import HarmonyCore

struct AlbumDetailView: View {
    @Environment(AppStore.self) private var store
    let album: Album
    @Environment(\.wideLayout) private var wide
    @State private var showingInfo = false
    @State private var motion: MotionArtworkStore.Cover?
    @State private var searched = false
    /// Whether the album was known to have a tall cover when the page opened. One found since fades in over the card,
    /// which stays until it's there.
    @State private var known: Bool?
    @AppStorage("artistDetailsEnabled") private var fetchesInfo = true
    @State private var page: AlbumPage?

    var body: some View {
        // Read from the library each time, so edits and removals show while the page is open.
        let current = store.album(album.id)
        let shown = current ?? album
        let songs = current?.songs ?? []
        let page = fetchesInfo ? page ?? store.motionArtwork.knownPage(for: songs.first) : nil
        ArtworkPage(cover: .album(shown.coverArt)) { alignment in
            let notes = page?.notes
            // Beside the cover, Apple Music has the description above the buttons.
            let beside = alignment == .leading
            heading(shown, alignment: alignment)
            if beside, let notes { AlbumNotes(album: shown, html: notes, beside: true) }
            if current != nil {
                PlaybackButtons(songs: songs, alignment: alignment) { FavoriteCircle(id: shown.id, kind: .album) }
            }
            if !beside, let notes { AlbumNotes(album: shown, html: notes, beside: false) }
        } content: {
            if current == nil {
                ContentUnavailableView("Album Removed", systemImage: "square.stack")
            } else {
                trackList(songs, albumArtist: shown.artistName, page: page)
            }
        }
        .task {
            let covers = store.motionArtwork, known = covers.hasTall(songs.first)
            self.known = known
            let found = await covers.expect(songs.first)
            // Only one that comes as a surprise fades in over the card.
            var change = Transaction()
            change.disablesAnimations = known
            withTransaction(change) {
                motion = found
                searched = true
            }
        }
        .task(id: fetchesInfo) {
            guard fetchesInfo, self.page == nil else { return }
            let known = store.motionArtwork.knownPage(for: songs.first) != nil
            let found = await store.motionArtwork.page(for: songs.first)
            withAnimation(known ? nil : .smooth(duration: 0.35)) { self.page = found }
        }
        .environment(\.pageMotion, pageMotion(songs.first))
        .sheet(isPresented: $showingInfo) {
            CollectionInfoView(
                title: shown.name, songs: songs,
                details: [
                    ("Artist", shown.artistName), ("Genre", shown.genre), ("Year", shown.year.map(String.init)),
                ])
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Album actions", systemImage: "ellipsis") {
                    SongCollectionActions(songs: songs)
                    Button("Album Info", systemImage: "info.circle") { showingInfo = true }
                }
                .disabled(songs.isEmpty)
            }
        }
    }

    /// Apple Music shows the tall cover on iPhone, and the square one on iPad.
    private func pageMotion(_ song: Song?) -> PageMotion {
        let covers = store.motionArtwork, found = motion ?? covers.cached(song)
        guard !wide, UIDevice.current.userInterfaceIdiom == .phone else { return PageMotion(square: found?.square) }
        let awaitsTall = found == nil && !searched && known ?? covers.hasTall(song)
        let preview = awaitsTall ? covers.preview(song) : nil
        return PageMotion(
            square: found?.square, tall: found?.tall ?? preview, awaitsTall: awaitsTall && preview == nil,
            fadesIn: known == false)
    }

    private func heading(_ album: Album, alignment: HorizontalAlignment) -> some View {
        let details = [album.genre?.trimmingCharacters(in: .whitespacesAndNewlines), album.year.map(String.init)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        // Spaced and sized like Apple Music's album header.
        return VStack(alignment: alignment, spacing: 0) {
            Text(album.name).collectionTitle()
            if let artist = artist(of: album) {
                NavigationLink(value: LibraryPage.artist(artist)) {
                    Text(album.artistName).font(.title3).foregroundStyle(.primary)
                }.buttonStyle(.plain).padding(.top, 4).accessibilityHint("Open artist page")
            } else {
                Text(album.artistName).font(.title3).foregroundStyle(.primary).padding(.top, 4)
            }
            if !details.isEmpty {
                Text(details).collectionDetails()
                    .padding(.top, 10)
            }
        }.collectionHeading(alignment)
    }

    private func artist(of album: Album) -> Artist? {
        guard let id = album.artistId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return store.artist(id) ?? Artist(id: id, name: album.artistName)
    }

    private func trackList(_ songs: [Song], albumArtist: String, page: AlbumPage?) -> some View {
        let multipleDiscs = songs.contains { ($0.discNumber ?? 1) > 1 }
        return LazyVStack(alignment: .leading, spacing: 0) {
            RowDivider()
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                VStack(alignment: .leading, spacing: 0) {
                    if multipleDiscs, index == 0 || (songs[index - 1].discNumber ?? 1) != (song.discNumber ?? 1) {
                        Text("Disc \(song.discNumber ?? 1)").font(.subheadline.weight(.semibold))
                            .modifier(SecondaryText()).padding(.top, 18).padding(.bottom, 8)
                    }
                    AlbumTrackRow(
                        song: song, number: song.track ?? index + 1,
                        showArtist: song.artistName != albumArtist, showsAlbum: false
                    ) {
                        store.player.play(songs, at: index)
                    }
                    RowDivider(inset: index == songs.count - 1 ? 0 : AlbumTrackRow.dividerInset)
                }
            }
            TrackListFooter(songs: songs, page: page)
        }
    }
}

/// How much music there is, below the songs of an album or playlist. An album's also has the day it came out and
/// who holds the rights, as in Apple Music.
struct TrackListFooter: View {
    @Environment(\.appTheme) private var theme
    let songs: [Song]
    var page: AlbumPage?

    var body: some View {
        // The day is the same everywhere, whatever the time zone.
        let released = page?.released?.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
        Text([released, SongSummary.long(songs), page?.copyright].compactMap(\.self).joined(separator: "\n"))
            .font(.subheadline).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 17)
    }
}

/// A numbered track row, shared by album and playlist pages.
struct AlbumTrackRow: View {
    /// Lines dividers up with the title, past the track number.
    static let dividerInset = number + 10
    private static let number: CGFloat = 24
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.roomyLayout) private var roomy
    let song: Song
    let number: Int
    let showArtist: Bool
    /// An extra "Remove from …" item for the row's menu.
    var removal: SongRemoval? = nil
    /// Whether the menu offers "Go to Album"; off on the album's own page.
    var showsAlbum = true
    let action: () -> Void

    var body: some View {
        let downloading = !store.isDownloaded(song.id)
        let font: Font = roomy ? .body : .rowTitle
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 10) {
                    PlayingMark(songID: song.id) {
                        Text(String(number)).foregroundStyle(theme.secondary).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                    }.font(font).frame(width: Self.number)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(font).foregroundStyle(.primary).lineLimit(2)
                        if showArtist {
                            Text(song.artistName).font(.rowDetail).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(TimeLabel.clock(Double(song.duration ?? 0))).font(roomy ? .subheadline : .rowDetail)
                        .monospacedDigit()
                        .foregroundStyle(theme.secondary)
                    // 54-point rows, as in Apple Music.
                }.frame(minHeight: 46).contentShape(Rectangle()).padding(.vertical, 4)
            }
            .buttonStyle(CardButtonStyle(dims: false)).fadedWhileDownloading(downloading)
            .songContextMenu(
                song, removal: removal,
                showsAlbum: showsAlbum)
            SongMenu(song: song, removal: removal, showsAlbum: showsAlbum).padding(.trailing, -3)
        }
    }
}
