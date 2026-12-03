import SwiftUI
import HarmonyCore

struct ArtistDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @AppStorage("artistDetailsEnabled") private var enabled = true
    let artist: Artist
    @State private var loading = true
    @State private var showsAbout = false
    @State private var showingInfo = false
    private var biography: ArtistBiography? { enabled ? store.artistProfiles.biography(artist) : nil }

    var body: some View {
        let albums = store.albums.filter { $0.artistId == artist.id }
        ScrollView {
            VStack(spacing: 0) {
                ArtworkHeaderView(id: nil, artist: artist)
                VStack(alignment: .leading, spacing: 24) {
                    Text(artist.name).font(.title2.weight(.bold))
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    if !albums.isEmpty {
                        let songs = store.songs(by: artist)
                        PlaybackButtons(songs: songs) {
                            FavoriteButton(id: artist.id, kind: .artist)
                        }
                    }
                    if let biography {
                        Button {
                            showsAbout = true
                        } label: {
                            Text(biography.text).font(.callout).foregroundStyle(theme.secondary)
                                .lineSpacing(4).lineLimit(2).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel("About \(artist.name)")
                            .accessibilityHint("Open the full artist biography")
                    } else if enabled, !loading, let error = store.artistProfiles.error(artist) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(error).font(.caption).foregroundStyle(theme.secondary)
                            Button("Retry") { Task { await load(force: true) } }
                        }
                    }
                    if !albums.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle(title: "Albums")
                            AlbumGrid(albums: albums)
                        }
                    }
                }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 28)
            }.frame(maxWidth: 640).frame(maxWidth: .infinity)
                .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .artworkPage()
        .toolbar {
            if !albums.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        SongCollectionActions(songs: store.songs(by: artist))
                        Button("Artist Info", systemImage: "info.circle") { showingInfo = true }
                    } label: {
                        Image(systemName: "ellipsis").foregroundStyle(.white)
                    }
                    .accessibilityLabel("Artist actions")
                }
            }
        }
        .task(id: "\(artist.id):\(enabled)") { await load() }
        .sheet(isPresented: $showingInfo) {
            let songs = store.songs(by: artist)
            let genres = Set(albums.compactMap(\.genre)).sorted().joined(separator: ", ")
            CollectionInfoView(
                title: artist.name, songs: songs,
                details: [("Albums", String(albums.count)), ("Genres", genres)])
        }
        .sheet(isPresented: $showsAbout) {
            if let biography {
                ArtistAboutSheet(biography: biography)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
    private func load(force: Bool = false) async {
        loading = true
        defer { loading = false }
        guard enabled else { return }
        async let photo = store.artistProfiles.load(artist, force: force)
        await store.artistProfiles.loadBiography(artist, force: force)
        _ = await photo
    }
}

private struct ArtistAboutSheet: View {
    @Environment(\.appTheme) private var theme
    let biography: ArtistBiography

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(biography.text).font(.body).lineSpacing(5).textSelection(.enabled)
                // Wikipedia's text is shared under CC BY-SA, which asks for a link back and the licence.
                Text(credit).font(.footnote).foregroundStyle(theme.secondary).tint(.white)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24)
        }
    }

    private var credit: AttributedString {
        let article = biography.articleURL.map { "[Wikipedia](\($0.absoluteString))" } ?? "Wikipedia"
        let markdown =
            "From \(article), available under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString("From Wikipedia, under CC BY-SA 4.0.")
    }
}
