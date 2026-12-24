import HarmonyCore
import SwiftUI

/// A shelf's title, which opens everything on it when there's more than fits.
private struct ShelfTitle: View {
    @Environment(\.appTheme) private var theme
    let title: String
    var page: LibraryPage?
    var body: some View {
        if let page {
            NavigationLink(value: page) {
                HStack(spacing: 8) {
                    text
                    Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(theme.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Shows all")
        } else {
            text
        }
    }

    private var text: some View {
        Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
    }
}

/// A row that scrolls sideways past the page's margins.
private struct Shelf<Items: View>: View {
    let title: String
    let page: LibraryPage?
    @ViewBuilder var items: Items
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ShelfTitle(title: title, page: page)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) { items }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .padding(.horizontal, -20)
        }
    }
}

/// All of a shelf, opened from its title.
struct ShelfPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView { content.scrollPageContent() }
            .navigationTitle(title)
            .pageBackground()
    }
}

struct AlbumShelf: View {
    @Environment(\.appTheme) private var theme
    let title: String
    let albums: [Album]
    /// Names the artist below each album instead of its year.
    var showsArtist = false
    @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1

    private func caption(_ album: Album) -> String {
        showsArtist ? album.artistName : album.released.map { String($0.year) } ?? " "
    }

    var body: some View {
        if !albums.isEmpty {
            Shelf(title: title, page: albums.count > 4 ? .albums(albums, title: title) : nil) {
                ForEach(albums) { album in
                    AlbumLink(album: album) {
                        VStack(alignment: .leading, spacing: 0) {
                            ArtworkView(id: album.coverArt, cornerRadius: 6).padding(.bottom, 6)
                            Text(album.name).font(.footnote).foregroundStyle(.primary).lineLimit(1)
                            Text(caption(album)).font(.footnote).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                        // Wider for the largest text sizes, which would cut every name short.
                        .frame(width: 166 * min(1.5, max(1, scale * 0.85)))
                        .contentShape(Rectangle()).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct SimilarArtists: View {
    let artists: [Artist]
    var body: some View {
        let title = "Similar Artists"
        Shelf(title: title, page: artists.count > 4 ? .artists(artists, title: title) : nil) {
            ForEach(artists) { artist in
                NavigationLink(value: LibraryPage.artist(artist)) {
                    VStack(spacing: 8) {
                        ArtistPortraitView(artist: artist, size: 300)
                            .frame(width: 107, height: 107).clipShape(Circle())
                        Text(artist.name).font(.subheadline).foregroundStyle(.primary)
                            .multilineTextAlignment(.center).lineLimit(2)
                    }.frame(width: 107).contentShape(Rectangle())
                }.buttonStyle(.plain).hoverEffect(.lift)
            }
        }
    }
}

/// The artist's newest album or single, on a card of its own.
struct LatestRelease: View {
    static let radius: CGFloat = 26
    static let height: CGFloat = 120
    @Environment(\.appTheme) private var theme
    let album: Album

    private var songs: String { album.songs.count == 1 ? "1 Song" : "\(album.songs.count) Songs" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        AlbumLink(album: album) {
            HStack(spacing: 12) {
                ArtworkView(id: album.coverArt, size: 300, cornerRadius: 8).frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 1) {
                    if let date = album.released?.text {
                        Text(date).font(.footnote).foregroundStyle(theme.secondary)
                    }
                    Text(album.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    Text(songs).font(.footnote).foregroundStyle(theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(minHeight: Self.height)
            .background(theme.elevated.opacity(0.9), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08)) }
            .contentShape(shape).accessibilityElement(children: .combine)
        }.accessibilityHint("Latest release")
    }
}

extension ReleaseDate {
    /// As much of the date as is known, such as "6 Nov 2026" or "2026".
    fileprivate var text: String {
        let day = day ?? 0, month = month ?? 0
        let calendar = Calendar(identifier: .gregorian)
        guard month > 0,
            let date = calendar.date(from: DateComponents(year: year, month: month, day: max(1, day)))
        else { return String(year) }
        let style = Date.FormatStyle(calendar: calendar).month(.abbreviated).year()
        return date.formatted(day > 0 ? style.day() : style)
    }
}

/// The artist's most played songs, five to a page, swiping sideways for the next five.
struct TopSongs: View {
    @Environment(\.appTheme) private var theme
    let songs: [Song]
    let loading: Bool
    /// The page in view, for the dots below.
    @State private var current: Int? = 0

    var body: some View {
        let title = "Top Songs"
        VStack(alignment: .leading, spacing: 9) {
            ShelfTitle(title: title, page: songs.count > 5 ? .songs(songs, title: title) : nil)
            if loading {
                // Hold the space until the ranking arrives, so the albums below don't jump.
                VStack(spacing: 0) { ForEach(0..<5, id: \.self) { _ in placeholder } }.accessibilityHidden(true)
            } else {
                pages
            }
        }
    }

    private var pages: some View {
        // The rest are a tap on the title away.
        let shown = min(songs.count, 20)
        let pages = stride(from: 0, to: shown, by: 5).map { $0..<min($0 + 5, shown) }
        return VStack(spacing: 6) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(pages.indices, id: \.self) { page in
                        VStack(spacing: 0) {
                            ForEach(pages[page], id: \.self) { index in
                                TopSongRow(songs: songs, index: index)
                                    .overlay(alignment: .bottom) {
                                        if index + 1 < pages[page].upperBound {
                                            RowDivider(inset: TopSongRow.dividerInset)
                                        }
                                    }
                            }
                        }
                        // The container width already excludes the 20-point margins, so each page fills the
                        // content width exactly and the next page starts off screen.
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition(id: $current)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .padding(.horizontal, -20)
            if pages.count > 1 { dots(count: pages.count) }
        }
    }

    /// One dot per page, the current one stretched into a short bar. Swiping turns pages; VoiceOver can
    /// adjust the dots directly.
    private func dots(count: Int) -> some View {
        let current = current ?? 0
        return HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { page in
                Capsule()
                    .fill(page == current ? Color.primary.opacity(0.8) : theme.secondary.opacity(0.35))
                    .frame(width: page == current ? 16 : 6, height: 6)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.2), value: current)
        .accessibilityElement()
        .accessibilityLabel("Top Songs page")
        .accessibilityValue("\(current + 1) of \(count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if current + 1 < count { withAnimation { self.current = current + 1 } }
            case .decrement: if current > 0 { withAnimation { self.current = current - 1 } }
            @unknown default: break
            }
        }
    }

    /// Same footprint as a `TopSongRow`.
    private var placeholder: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 5).fill(theme.surface)
                .frame(width: TopSongRow.cover, height: TopSongRow.cover)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(theme.surface).frame(width: 150, height: 12)
                Capsule().fill(theme.surface).frame(width: 90, height: 10)
            }
            Spacer()
        }.padding(.vertical, TopSongRow.margin)
    }
}

/// A song with its album and year, since the page already names the artist.
private struct TopSongRow: View {
    static let cover: CGFloat = 52
    static let margin: CGFloat = 4.5
    static let dividerInset = cover + 12
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    let songs: [Song]
    let index: Int

    var body: some View {
        let song = songs[index]
        let year = store.album(song.albumId)?.released.map { String($0.year) }
        let caption = [song.album, year].compactMap(\.self)
        let downloading = !store.isDownloaded(song.id)
        HStack(spacing: 8) {
            Button {
                store.player.play(songs, at: index)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(id: song.coverArt, size: 192, cornerRadius: 5)
                        .frame(width: Self.cover, height: Self.cover)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(.callout).foregroundStyle(.primary)
                        Text(caption.joined(separator: " · ")).font(.footnote).foregroundStyle(theme.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    PlayingMark(songID: song.id) {}
                }.padding(.vertical, Self.margin).contentShape(Rectangle())
            }.buttonStyle(.plain).fadedWhileDownloading(downloading)
            SongMenu(song: song)
        }
    }
}
