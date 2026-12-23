import SwiftUI
import HarmonyCore

struct AlbumDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(\.wideLayout) private var wide
    let album: Album
    @State private var showingInfo = false

    var body: some View {
        // Read from the library each time, so edits and removals show while the page is open.
        let current = store.album(album.id)
        let shown = current ?? album
        let songs = current?.songs ?? []
        ScrollView {
            VStack(spacing: 0) {
                CollectionHeader {
                    CoverHeaderView(id: shown.coverArt, card: true)
                } details: { alignment in
                    heading(shown, alignment: alignment)
                    if current != nil {
                        PlaybackButtons(songs: songs, alignment: alignment) {
                            FavoriteButton(id: album.id, kind: .album)
                        }
                    }
                } compact: {
                    CoverHeaderView(id: shown.coverArt)
                }
                Group {
                    if current == nil {
                        ContentUnavailableView("Album removed", systemImage: "square.stack")
                    } else {
                        trackList(songs, albumArtist: shown.artistName)
                    }
                }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 28)
            }.frame(maxWidth: wide ? 1000 : 640).frame(maxWidth: .infinity)
                .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .scrollIndicators(.never)
        .modifier(CoverPageBackground(id: shown.coverArt))
        .artworkPage()
        .sheet(isPresented: $showingInfo) {
            CollectionInfoView(
                title: shown.name, songs: songs,
                details: [
                    ("Artist", shown.artistName), ("Genre", shown.genre), ("Year", shown.year.map(String.init)),
                ])
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    SongCollectionActions(songs: songs)
                    Button("Album Info", systemImage: "info.circle") { showingInfo = true }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.primary)
                }
                .disabled(songs.isEmpty).accessibilityLabel("Album actions")
            }
        }
    }

    private func heading(_ album: Album, alignment: HorizontalAlignment) -> some View {
        let details = [album.genre?.trimmingCharacters(in: .whitespacesAndNewlines), album.year.map(String.init)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        // Spaced and sized like Apple Music's album header.
        return VStack(alignment: alignment, spacing: 0) {
            Text(album.name).font(alignment == .leading ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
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
            Divider().overlay(theme.border)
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
                    Divider().overlay(theme.border).padding(.leading, 38)
                }
            }
            Text(SongSummary.text(songs)).font(.caption).foregroundStyle(theme.secondary).padding(.top, 20)
        }
    }
}

/// A numbered track row, shared by album and playlist pages.
struct AlbumTrackRow: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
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
                    Group {
                        if interface.current?.id == song.id {
                            PlayingIndicator()
                        } else {
                            Text(String(number)).foregroundStyle(theme.secondary).monospacedDigit()
                        }
                    }.font(.body).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.body)
                            .foregroundStyle(interface.current?.id == song.id ? theme.accent : .primary).lineLimit(2)
                        if showArtist {
                            Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(TimeLabel.clock(Double(song.duration ?? 0))).font(.caption).monospacedDigit()
                        .foregroundStyle(theme.secondary)
                    // 54-point rows, as in Apple Music.
                }.frame(minHeight: 46).contentShape(Rectangle()).padding(.vertical, 4)
                    .opacity(downloading ? 0.4 : 1)
            }.buttonStyle(.plain).disabled(downloading)
                .accessibilityValue(downloading ? "Not downloaded" : "")
            SongMenu(song: song, removal: removal, showsAlbum: showsAlbum)
        }
    }
}
