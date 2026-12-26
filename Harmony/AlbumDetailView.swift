import SwiftUI
import HarmonyCore

struct AlbumDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    let album: Album
    @Environment(\.wideLayout) private var wide
    @State private var showingInfo = false
    @State private var motion: MotionArtworkStore.Cover?
    @State private var searched = false
    @AppStorage("artistDetailsEnabled") private var fetchesInfo = true
    @State private var notes: String?

    var body: some View {
        // Read from the library each time, so edits and removals show while the page is open.
        let current = store.album(album.id)
        let shown = current ?? album
        let songs = current?.songs ?? []
        ArtworkPage(cover: .album(shown.coverArt)) { alignment in
            let notes = fetchesInfo ? notes ?? store.motionArtwork.knownNotes(songs.first) : nil
            // Beside the cover, Apple Music has the description above the buttons.
            let beside = alignment == .leading
            heading(shown, alignment: alignment)
            if beside, let notes { AlbumNotes(album: shown, html: notes, beside: true) }
            if current != nil {
                PlaybackButtons(songs: songs, alignment: alignment) { FavoriteCircle(id: album.id, kind: .album) }
            }
            if !beside, let notes { AlbumNotes(album: shown, html: notes, beside: false) }
        } content: {
            if current == nil {
                ContentUnavailableView("Album removed", systemImage: "square.stack")
            } else {
                trackList(songs, albumArtist: shown.artistName)
            }
        }
        .task {
            let covers = store.motionArtwork, known = covers.hasTall(songs.first)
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
            guard fetchesInfo, notes == nil else { return }
            let known = store.motionArtwork.knownNotes(songs.first) != nil
            let found = await store.motionArtwork.notes(songs.first)
            withAnimation(known ? nil : .smooth(duration: 0.35)) { notes = found }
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
        return PageMotion(
            square: found?.square, tall: found?.tall, awaitsTall: found == nil && !searched && covers.hasTall(song))
    }

    private func heading(_ album: Album, alignment: HorizontalAlignment) -> some View {
        let details = [album.genre?.trimmingCharacters(in: .whitespacesAndNewlines), album.year.map(String.init)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        // Spaced and sized like Apple Music's album header.
        return VStack(alignment: alignment, spacing: 0) {
            Text(album.name).collectionTitle()
            if let artist = artist(of: album) {
                NavigationLink(value: LibraryPage.artist(artist)) {
                    Text(album.artistName).font(.title3).foregroundStyle(.primary.opacity(0.9))
                }.buttonStyle(.plain).padding(.top, 4).accessibilityHint("Open artist page")
            } else {
                Text(album.artistName).font(.title3).foregroundStyle(.primary.opacity(0.9)).padding(.top, 4)
            }
            if !details.isEmpty {
                Text(details).font(.footnote.weight(.semibold)).foregroundStyle(.primary.opacity(0.6))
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

    private func trackList(_ songs: [Song], albumArtist: String) -> some View {
        let multipleDiscs = songs.contains { ($0.discNumber ?? 1) > 1 }
        return LazyVStack(alignment: .leading, spacing: 0) {
            RowDivider()
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                VStack(alignment: .leading, spacing: 0) {
                    if multipleDiscs, index == 0 || (songs[index - 1].discNumber ?? 1) != (song.discNumber ?? 1) {
                        Text("DISC \(song.discNumber ?? 1)").font(.caption.weight(.semibold)).tracking(1.5)
                            .foregroundStyle(theme.secondary).padding(.top, 18).padding(.bottom, 8)
                    }
                    AlbumTrackRow(
                        song: song, number: song.track ?? index + 1,
                        showArtist: song.artistName != albumArtist, showsAlbum: false
                    ) {
                        store.player.play(songs, at: index)
                    }
                    RowDivider(inset: AlbumTrackRow.dividerInset)
                }
            }
            Text(SongSummary.text(songs)).font(.caption).foregroundStyle(theme.secondary).padding(.top, 20)
        }
    }
}

/// A numbered track row, shared by album and playlist pages.
struct AlbumTrackRow: View {
    /// Lines dividers up with the title, past the track number.
    static let dividerInset: CGFloat = 38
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
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 10) {
                    PlayingMark(songID: song.id) {
                        Text(String(number)).foregroundStyle(theme.secondary).monospacedDigit()
                    }.font(.body).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.body).foregroundStyle(.primary).lineLimit(2)
                        if showArtist {
                            Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(TimeLabel.clock(Double(song.duration ?? 0))).font(roomy ? .subheadline : .caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.secondary)
                    // 54-point rows, as in Apple Music.
                }.frame(minHeight: 46).contentShape(Rectangle()).padding(.vertical, 4)
            }.buttonStyle(.card).fadedWhileDownloading(downloading)
            SongMenu(song: song, removal: removal, showsAlbum: showsAlbum)
        }
    }
}
