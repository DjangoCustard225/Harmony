import SwiftUI
import HarmonyCore

struct AlbumDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    let album: Album
    @State private var showingInfo = false

    var body: some View {
        // Read from the library each time, so edits and removals show while the page is open.
        let current = store.album(album.id)
        let shown = current ?? album
        let songs = current?.songs ?? []
        ScrollView {
            VStack(spacing: 0) {
                ArtworkHeaderView(id: shown.coverArt)
                VStack(spacing: 24) {
                    heading(shown)
                    if current == nil {
                        ContentUnavailableView(
                            "Album removed", systemImage: "square.stack",
                            description: Text("This album is no longer in your library."))
                    } else {
                        PlaybackButtons(songs: songs) {
                            FavoriteButton(id: album.id, kind: .album)
                        }
                        trackList(songs, albumArtist: shown.artistName)
                    }
                }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 28)
            }.frame(maxWidth: 640).frame(maxWidth: .infinity)
                .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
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
                    Image(systemName: "ellipsis").foregroundStyle(.white)
                }
                .disabled(songs.isEmpty).accessibilityLabel("Album actions")
            }
        }
    }

    private func heading(_ album: Album) -> some View {
        let details = [album.genre?.trimmingCharacters(in: .whitespacesAndNewlines), album.year.map(String.init)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(spacing: 8) {
            Text(album.name).font(.title2.weight(.bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let artist = artist(of: album) {
                NavigationLink {
                    ArtistDetailView(artist: artist)
                } label: {
                    Text(album.artistName).font(.title3).foregroundStyle(.white.opacity(0.9))
                        .frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityHint("Open artist page")
            } else {
                Text(album.artistName).font(.title3).foregroundStyle(.white.opacity(0.9))
            }
            if !details.isEmpty {
                Text(details).font(.subheadline.weight(.medium)).foregroundStyle(theme.secondary)
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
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
                    if multipleDiscs, index == 0 || songs[index - 1].discNumber != song.discNumber {
                        Text("DISC \(song.discNumber ?? 1)").font(.caption.weight(.semibold)).tracking(1.5)
                            .foregroundStyle(theme.secondary).padding(.top, 18).padding(.bottom, 8)
                    }
                    AlbumTrackRow(
                        song: song, number: song.track ?? index + 1,
                        showArtist: song.artistName != albumArtist
                    ) {
                        store.player.play(songs, at: index)
                    }
                    Divider().overlay(theme.border).padding(.leading, 34)
                }
            }
            Text(SongSummary.text(songs)).font(.caption).foregroundStyle(theme.secondary).padding(.top, 20)
        }
    }
}

/// A numbered track row, shared by album and playlist pages.
struct AlbumTrackRow: View {
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var interface: PlaybackInterfaceState
    let song: Song
    let number: Int
    let showArtist: Bool
    /// An extra "Remove from …" item for the row's menu.
    var removal: SongRemoval? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Group {
                        if interface.current?.id == song.id {
                            PlayingIndicator()
                        } else {
                            Text(String(number)).foregroundStyle(theme.secondary).monospacedDigit()
                        }
                    }.font(.body).frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.body.weight(.medium))
                            .foregroundStyle(interface.current?.id == song.id ? theme.accent : .white).lineLimit(2)
                        if showArtist {
                            Text(song.artistName).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(TimeLabel.clock(Double(song.duration ?? 0))).font(.caption).monospacedDigit()
                        .foregroundStyle(theme.secondary)
                }.frame(minHeight: 56).contentShape(Rectangle()).padding(.vertical, 4)
            }.buttonStyle(.plain)
            SongMenu(song: song, removal: removal)
        }
    }
}
