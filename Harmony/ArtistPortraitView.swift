import HarmonyCore
import SwiftUI

/// Loads an artist's photo and hands it to the view that draws it, or `nil` until it's there.
struct ArtistPhoto<Content: View>: View {
    @Environment(AppStore.self) private var store
    @AppStorage("artistDetailsEnabled") private var enabled = true
    let artist: Artist
    /// Pixel size to decode.
    let size: Int
    @ViewBuilder let content: (UIImage?) -> Content
    @State private var loaded: UIImage?

    private struct Request: Equatable {
        let artist: String
        let revision: Int
        let enabled: Bool
        let photo: URL?
    }

    var body: some View {
        // A photo in memory shows in the first frame, so scrolling back doesn't flash the placeholder.
        let shown =
            enabled
            ? store.artistProfiles.cached(artist).flatMap { store.artistProfiles.cachedPhoto($0, size: size) } ?? loaded
            : nil
        content(shown)
            .task(
                id: Request(
                    artist: artist.id, revision: store.artistProfiles.revision(artist), enabled: enabled,
                    // Deezer's photo shows until Apple Music's has been found.
                    photo: store.artistProfiles.cached(artist)?.photoURL)
            ) {
                guard enabled else { loaded = nil; return }
                // Lookups wait in line, so artists that only scroll past don't hold up the ones on screen.
                if store.artistProfiles.cached(artist) == nil {
                    guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                }
                let profile = await store.artistProfiles.load(artist)
                guard !Task.isCancelled else { return }
                if let profile { loaded = await store.artistProfiles.photo(profile, size: size) } else { loaded = nil }
            }
            .accessibilityHidden(true)
    }
}

/// An artist's photo in a square, or a silhouette without one.
struct ArtistPortraitView: View {
    let artist: Artist
    /// Pixel size to decode; list rows pass a small one.
    var size = 1200

    var body: some View {
        ArtistPhoto(artist: artist, size: size) { photo in
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let photo { Image(uiImage: photo).resizable().scaledToFill() } else { ArtistPlaceholder() }
                }.clipped()
        }
    }
}

struct ArtistPlaceholder: View {
    var body: some View {
        GeometryReader { proxy in
            Color.primary.opacity(0.06).overlay {
                Image(systemName: "person.fill").resizable().scaledToFit()
                    .foregroundStyle(.primary.opacity(0.25)).padding(proxy.size.width * 0.28)
            }
        }
    }
}
