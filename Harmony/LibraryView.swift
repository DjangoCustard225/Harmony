import SwiftUI
import HarmonyCore

enum LibraryCategory: String {
    case albums, artists, songs
    var title: String { rawValue.capitalized }
}

/// The Library tab: links into the library, then the newest albums.
struct LibraryHomeView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // The sidebar lists these itself.
                if !navigation.hasSidebar {
                    ForEach(LibrarySection.allCases) { section in
                        link(section)
                        Divider().overlay(theme.border).padding(.leading, section == .favorites ? 0 : 48)
                    }
                }
                if !store.isLibraryLoaded {
                    LibraryLoadingIndicator().frame(maxWidth: .infinity).padding(.top, 40)
                } else if store.recentAlbums.isEmpty {
                    LibraryEmptyState(title: "No music yet", symbol: "music.note").padding(.top, 40)
                } else {
                    if !navigation.hasSidebar {
                        Text("Recently Added").font(.title2.weight(.bold)).foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 28).padding(.bottom, 14)
                    }
                    AlbumGrid(albums: store.recentAlbums)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .scrollIndicators(.never)
        .navigationTitle(navigation.hasSidebar ? "Recently Added" : "Library")
        .pageBackground()
    }

    private func link(_ section: LibrarySection) -> some View {
        NavigationLink(value: LibraryPage.section(section)) {
            HStack(spacing: 16) {
                Image(systemName: section.symbol).font(.title3).foregroundStyle(theme.secondary).frame(width: 32)
                Text(section.title).font(.title3).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondary)
            }
            .padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Shown at launch while a large library is read. Most are ready sooner, so it waits rather than flash.
struct LibraryLoadingIndicator: View {
    @State private var visible = false

    var body: some View {
        ProgressView().opacity(visible ? 1 : 0).task {
            try? await Task.sleep(for: .milliseconds(400))
            visible = true
        }
    }
}

/// The full list of albums, artists or songs, opened from the Library tab.
struct LibraryView: View {
    @Environment(\.appTheme) private var theme
    @Environment(AppStore.self) private var store
    private var player: PlayerStore { store.player }
    let category: LibraryCategory
    private var albums: [Album] { store.albums }
    private var songs: [Song] { store.songs }
    private var isEmpty: Bool {
        switch category {
        case .albums: albums.isEmpty
        case .artists: store.artists.isEmpty
        case .songs: songs.isEmpty
        }
    }
    var body: some View {
        @Bindable var store = store
        Group {
            if isEmpty {
                emptyState
            } else {
                ScrollView {
                    content.padding(.horizontal, 16).padding(.vertical, 12)
                        .background { NativeScrollToTop().frame(width: 0, height: 0) }
                }
                .scrollIndicators(.never)
            }
        }
        .navigationTitle(category.title)
        .toolbar {
            // Sorting has nothing to act on in an empty library.
            if category == .albums && !isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort albums", selection: $store.albumOrder) {
                            ForEach(AlbumOrder.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Sort albums")
                }
            }
            if category == .songs && !isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Shuffle", systemImage: "shuffle") { player.shuffle(songs) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section("Sort by") {
                            Picker("Sort songs", selection: $store.songOrder) {
                                ForEach(SongSortOrder.allCases) { order in Text(order.title).tag(order) }
                            }
                        }
                        Section("Order") {
                            Picker("Sort direction", selection: $store.songSortReversed) {
                                Text(store.songOrder.forwardLabel).tag(false)
                                Text(store.songOrder.reverseLabel).tag(true)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }.accessibilityLabel("Sort songs")
                }
            }
        }
        .pageBackground()
    }

    @ViewBuilder private var content: some View {
        switch category {
        case .albums:
            AlbumGrid(albums: albums)
        case .artists:
            ArtistList(artists: store.artists)
        case .songs:
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    VStack(spacing: 0) {
                        SongRow(song: song) { player.play(songs, at: index) }
                        Divider().overlay(theme.border).padding(.leading, 66)
                    }
                }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch category {
        case .albums:
            LibraryEmptyState(
                title: "No albums yet", symbol: "square.stack")
        case .artists:
            LibraryEmptyState(
                title: "No artists yet", symbol: "person.2")
        case .songs:
            LibraryEmptyState(
                title: "No songs yet", symbol: "music.note")
        }
    }
}

struct ArtistRow: View {
    let artist: Artist
    var body: some View {
        HStack(spacing: 10) {
            ArtistPortraitView(artist: artist, cornerRadius: 32, size: 192)
                .frame(width: 64, height: 64).clipShape(Circle())
            Text(artist.name).font(.headline).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
}

/// Artists as rows, or as a grid of portraits where there's room.
struct ArtistList: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.wideLayout) private var wide
    let artists: [Artist]
    var divided = true

    var body: some View {
        if wide {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 20, alignment: .top)], spacing: 24
            ) {
                ForEach(artists) { artist in
                    NavigationLink(value: LibraryPage.artist(artist)) {
                        VStack(spacing: 10) {
                            ArtistPortraitView(artist: artist, cornerRadius: 0, size: 480)
                                .aspectRatio(1, contentMode: .fit).clipShape(Circle())
                            Text(artist.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                .lineLimit(2).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).hoverEffect(.lift)
                }
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(artists) { artist in
                    VStack(spacing: 0) {
                        NavigationLink(value: LibraryPage.artist(artist)) { ArtistRow(artist: artist) }
                            .buttonStyle(.plain)
                        if divided { Divider().overlay(theme.border).padding(.leading, 74) }
                    }
                }
            }
        }
    }
}
