import HarmonyCore
import SwiftUI
import UIKit

/// Genres as coloured tiles, like on Apple Music's search page.
struct GenreTiles: View {
    @Environment(AppStore.self) private var store
    let genres: [Genre]

    var body: some View {
        // Counted in the library's order, so a genre has the same colour on every page.
        let places = Dictionary(
            store.genres.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            ForEach(genres) { genre in
                NavigationLink(value: LibraryPage.genre(genre.name)) {
                    GenreTile(genre: genre, index: places[genre.id] ?? 0)
                }
                .buttonStyle(CardButtonStyle(dims: false))
                .artworkMenu {
                    GenreMenuItems(genre: genre)
                } preview: {
                    GenrePreview(genre: genre)
                }
            }
        }
    }
}

/// A view of its own, so a genre's songs are only gathered once its menu opens.
private struct GenreMenuItems: View {
    @Environment(AppStore.self) private var store
    let genre: Genre
    var body: some View {
        GoToButton(title: "Go to Genre", page: .genre(genre.name))
        SongCollectionActions(songs: genre.albumIDs.compactMap { store.album($0) }.flatMap(\.songs))
    }
}

private struct GenreTile: View {
    @Environment(AppStore.self) private var store
    let genre: Genre
    /// Its place in the library's list, which decides its colour.
    let index: Int
    /// The picture this tile made, and what it shows: another cover or colour needs a new one.
    @State private var made: (key: NSString, picture: UIImage)?
    /// Grows with the text, so long names still fit.
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 96
    private var art: GenreArt { store.genreArt }

    var body: some View {
        let color = GenreArt.color(at: index), cover = art.cover(for: genre, in: store)
        let key = "\(index):\(cover ?? "")" as NSString
        Color(color)
            .overlay {
                // A picture made earlier shows in the tile's first frame when it scrolls back in.
                if let picture = art.pictures.object(forKey: key) ?? (made?.key == key ? made?.picture : nil) {
                    Image(uiImage: picture).resizable().scaledToFill().transition(.opacity)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(genre.name).font(.headline).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(
                    .leading
                )
                .shadow(color: .black.opacity(0.35), radius: 3).padding(12)
            }
            .frame(height: max(96, height))
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)) }
            .contentShape(.rect(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityValue(counted(genre.albumIDs.count, "album"))
            // Covers are read again after their songs' tags, which starts a new session.
            .task(id: "\(store.sessionID):\(key)") {
                guard art.pictures.object(forKey: key) == nil, let library = store.library, let cover,
                    let image = await store.artwork.image(id: cover, library: library, size: 300)
                else { return }
                let tinted = await image.tinted(color)
                guard !Task.isCancelled else { return }
                art.pictures.setObject(tinted, forKey: key)
                withAnimation(.easeOut(duration: 0.25)) { made = (key, tinted) }
            }
    }
}

/// A cover for each genre, where possible one that no other tile has, and the finished pictures.
@MainActor
final class GenreArt {
    private var covers: [String: String] = [:]
    /// About 0.6 MB each, kept so tiles don't tint their cover again.
    let pictures = NSCache<NSString, UIImage>()

    init() { pictures.countLimit = 60 }

    /// Covers may be other pictures now.
    func clear() { pictures.removeAllObjects() }

    func cover(for genre: Genre, in store: AppStore) -> String? {
        let choices = genre.albumIDs.prefix(12).compactMap { store.album($0)?.coverArt }
        if let cover = covers[genre.name], choices.contains(cover) { return cover }
        let cover = choices.first { !covers.values.contains($0) } ?? choices.first
        covers[genre.name] = cover
        return cover
    }

    static func color(at index: Int) -> UIColor { colors[index % colors.count] }

    private static let colors: [UIColor] = [
        (233, 51, 72), (227, 102, 138), (132, 133, 48), (206, 109, 41), (107, 139, 232), (172, 190, 46),
        (120, 84, 214), (38, 158, 150), (222, 172, 52), (92, 176, 70), (196, 72, 190),
    ].map { UIColor(red: $0 / 255, green: $1 / 255, blue: $2 / 255, alpha: 1) }
}

extension UIImage {
    /// The middle of the picture in shades of one colour. Drawn once, off the main thread, so scrolling
    /// doesn't have to blend anything.
    @concurrent fileprivate func tinted(_ color: UIColor) async -> UIImage {
        let canvas = CGSize(width: 540, height: 304),
            scale = max(canvas.width / size.width, canvas.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            let all = CGRect(origin: .zero, size: canvas)
            draw(
                in: CGRect(
                    x: (canvas.width - drawn.width) / 2, y: (canvas.height - drawn.height) / 2, width: drawn.width,
                    height: drawn.height))
            // Grey, then lifted a little so dark covers still show the colour.
            UIColor.gray.setFill()
            context.fill(all, blendMode: .saturation)
            UIColor(white: 1, alpha: 0.3).setFill()
            context.fill(all, blendMode: .normal)
            color.setFill()
            context.fill(all, blendMode: .multiply)
        }
    }
}
