import CoreImage
import HarmonyCore
import SwiftUI

/// An artist's photo across the top of the page, fading into it below.
struct ArtworkHeaderView: View {
    let artist: Artist
    /// The colour the artwork fades into.
    let fade: Color
    /// How far the photo's colours reach below it, behind the name and buttons.
    nonisolated fileprivate static let extensionHeight: CGFloat = 140

    var body: some View {
        ArtistPhoto(artist: artist, size: 1200) { photo in
            HeaderPicture(artist: artist, photo: photo, fade: fade)
        }
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}

/// The photo is faded and blurred into one picture ahead of time. Scrolling then only moves that picture,
/// without laying anything out or masking it again for each frame.
private struct HeaderPicture: View {
    @Environment(AppStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    let artist: Artist
    let photo: UIImage?
    let fade: Color
    @State private var width: CGFloat = 0
    @State private var made: UIImage?

    /// Finished pictures of the last few artists, to show in the first frame when going back to one.
    private static let finished: NSCache<UIImage, UIImage> = {
        let cache = NSCache<UIImage, UIImage>()
        cache.countLimit = 4
        return cache
    }()

    var body: some View {
        let picture = photo.flatMap { Self.finished.object(forKey: $0) ?? made }
        // Cover fractional-pixel gaps while the native scroll view restores its top inset.
        let overlap = 1 / max(1, displayScale)
        Color.clear.aspectRatio(1, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay {
                ZStack {
                    layers(picture)
                        // Scrolling up, the photo falls behind the page.
                        .visualEffect { content, proxy in
                            content.offset(y: max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY) * 0.6)
                        }
                    fadeOut.animation(.easeOut(duration: 0.25), value: fade)
                }
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.black.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 140)
                }
                .clipped()
                // Pulled down, it grows up to the top of the screen.
                .visualEffect { content, proxy in
                    let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY)
                    let side = max(1, proxy.size.height - ArtworkHeaderView.extensionHeight)
                    return content.scaleEffect(
                        (side + pull) / side, anchor: UnitPoint(x: 0.5, y: side / max(1, proxy.size.height)))
                }
                .padding(.bottom, -ArtworkHeaderView.extensionHeight)
                .padding([.top, .horizontal], -overlap)
            }
            .task(id: Request(photo: photo.map(ObjectIdentifier.init), width: width)) {
                guard let photo, width > 0 else { return }
                if Self.finished.object(forKey: photo)?.size.width == width { return }
                let picture = await photo.headerPicture(
                    width: width, extended: ArtworkHeaderView.extensionHeight, scale: displayScale)
                guard !Task.isCancelled, let picture else { return }
                Self.finished.setObject(picture, forKey: photo)
                made = picture
            }
    }

    private struct Request: Equatable {
        let photo: ObjectIdentifier?
        let width: CGFloat
    }

    private func layers(_ picture: UIImage?) -> some View {
        // The silhouette is only for artists without a photo, not for one that's about to show.
        let expected = photo != nil || store.artistProfiles.cached(artist)?.photoURL != nil
        return ZStack {
            if let picture {
                Image(uiImage: picture).resizable().transition(.opacity)
            } else if !expected {
                ArtistPlaceholder()
                    .mask { LinearGradient(colors: [.white, .white, .clear], startPoint: .top, endPoint: .bottom) }
                    .padding(.bottom, ArtworkHeaderView.extensionHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.25), value: picture == nil)
    }

    /// Strong enough behind the name to read it on any photo. Black text needs more help.
    private var fadeOut: some View {
        LinearGradient(
            stops: colorScheme == .light
                ? [
                    .init(color: fade.opacity(0), location: 0.4),
                    .init(color: fade.opacity(0.4), location: 0.55),
                    .init(color: fade.opacity(0.8), location: 0.66),
                    .init(color: fade, location: 0.95),
                ]
                : [
                    .init(color: fade.opacity(0), location: 0.46),
                    .init(color: fade.opacity(0.4), location: 0.66),
                    .init(color: fade.opacity(0.75), location: 0.83),
                    .init(color: fade, location: 1),
                ],
            startPoint: .top, endPoint: .bottom)
    }
}

extension UIImage {
    /// Without colour management, colours mix as they do in a live blur.
    private static let blurring = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// The photo fading into a blurred copy of itself, which carries its colours on below its lower edge.
    @concurrent fileprivate func headerPicture(width: CGFloat, extended: CGFloat, scale: CGFloat) async -> UIImage? {
        guard let glow = headerGlow(width: width, extended: extended) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: width + extended)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: canvas.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.drawFaded(
                in: canvas, stops: [(0, 0), (0.32, 0), (0.55, 1), (0.78, 1), (1, 0)]
            ) { glow.draw(in: canvas) }
            let square = CGRect(x: 0, y: 0, width: width, height: width)
            context.drawFaded(in: square, stops: [(0, 1), (0.5, 1), (0.72, 0.7), (1, 0)]) {
                draw(in: filling(square))
            }
        }
    }

    /// The photo, stretched below its lower edge and blurred. A point per pixel is plenty for a blur this soft.
    private func headerGlow(width: CGFloat, extended: CGFloat) -> UIImage? {
        let canvas = CGRect(x: 0, y: 0, width: width.rounded(), height: (width + extended).rounded())
        // Past the edges, so the blur has something to draw on there.
        let margin: CGFloat = 96
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let stretched = UIGraphicsImageRenderer(size: canvas.insetBy(dx: -margin, dy: -margin).size, format: format)
            .image { context in
                let area = CGRect(
                    x: margin - canvas.width * 0.06, y: margin, width: canvas.width * 1.12,
                    height: width + extended + 64)
                context.clip(to: area)
                draw(in: filling(area))
            }
        guard let source = stretched.cgImage else { return nil }
        let blurred = CIImage(cgImage: source).applyingGaussianBlur(sigma: 32)
        // Core Image counts from the bottom.
        let bottom = CGFloat(source.height) - margin - canvas.height
        let area = CGRect(x: margin, y: bottom, width: canvas.width, height: canvas.height)
        return Self.blurring.createCGImage(blurred, from: area).map { UIImage(cgImage: $0) }
    }

    /// Where to draw the photo so that its middle square fills `area`, stretched with it.
    private func filling(_ area: CGRect) -> CGRect {
        let shorter = max(1, min(size.width, size.height))
        let drawn = CGSize(width: area.width * size.width / shorter, height: area.height * size.height / shorter)
        return CGRect(
            x: area.midX - drawn.width / 2, y: area.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
    }
}

extension CGContext {
    /// Draws inside `area`, as opaque from top to bottom as `stops` say (place, opacity).
    fileprivate func drawFaded(in area: CGRect, stops: [(CGFloat, CGFloat)], _ drawing: () -> Void) {
        let colors = stops.map { UIColor(white: 1, alpha: $0.1).cgColor } as CFArray
        guard
            let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: stops.map(\.0))
        else { return }
        saveGState()
        clip(to: area)
        beginTransparencyLayer(auxiliaryInfo: nil)
        drawing()
        setBlendMode(.destinationIn)
        drawLinearGradient(
            gradient, start: CGPoint(x: area.midX, y: area.minY), end: CGPoint(x: area.midX, y: area.maxY), options: [])
        endTransparencyLayer()
        restoreGState()
    }
}

struct ArtworkScrollEdges: ViewModifier {
    /// Whether text that scrolls up to the clock is blurred there.
    var blursText = false
    @Environment(\.wideLayout) private var wide
    @State private var textAtTop = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { [blursText, wide] in
                // The name sits near the bottom of the photo, which is as tall as the page is wide.
                blursText && $0.contentOffset.y > (wide ? 40 : min(640, $0.containerSize.width) - 120)
            } action: {
                textAtTop = $1
            }
            // Full-bleed artwork handles the top edge itself. Keep its viewport fixed as
            // navigation controls minimize, and avoid switching a second edge backdrop.
            .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .navigationBar)
            .scrollEdgeEffectHidden(!textAtTop, for: .top)
    }
}

/// What the top of an `ArtworkPage` shows: an album's cover, up to four covers of a playlist, or an
/// artist's photo.
enum PageCover {
    case album(String?), playlist([String]), artist(Artist)
}

/// The scaffold shared by album, artist and playlist pages, with the page's heading and content below
/// the cover and a transparent navigation bar above. Album and playlist pages show the cover as a card
/// on a page coloured from it, and stay dark. Artist pages show a full-bleed photo that stretches on
/// pull and fades into a page of its colour. Without a photo they follow the appearance setting.
struct ArtworkPage<Header: View, Content: View>: View {
    let cover: PageCover
    /// The heading, given the alignment to lay it out with.
    @ViewBuilder var header: (HorizontalAlignment) -> Header
    @ViewBuilder var content: Content
    @Environment(\.appTheme) private var theme
    @Environment(\.wideLayout) private var wide
    @Environment(AppStore.self) private var store

    private var card: Bool { if case .artist = cover { false } else { true } }
    private var dark: Bool {
        if case .artist(let artist) = cover { store.artistProfiles.hasPhoto(artist) } else { true }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                CollectionHeader(overlap: card ? 0 : 57) {
                    switch cover {
                    case .album(let id): CoverHeaderView(ids: [id].compactMap(\.self), card: true)
                    case .playlist(let ids): CoverHeaderView(ids: ids, card: true)
                    case .artist(let artist):
                        ArtistPortraitView(artist: artist, size: 600).clipShape(Circle())
                            .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
                    }
                } details: { alignment in
                    header(alignment)
                } compact: {
                    switch cover {
                    case .album(let id): CoverHeaderView(ids: [id].compactMap(\.self))
                    case .playlist(let ids): CoverHeaderView(ids: ids)
                    case .artist(let artist): ArtworkHeaderView(artist: artist, fade: theme.background)
                    }
                }
                VStack(spacing: 24) { content }
                    .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 28)
            }.frame(maxWidth: wide ? 1000 : 640).frame(maxWidth: .infinity)
                .background { NativeScrollToTop().frame(width: 0, height: 0) }
        }
        .modifier(CoverBackground(cover: cover))
        .artworkPage(alwaysDark: dark, blursText: !card)
    }
}

extension View {
    fileprivate func artworkPage(alwaysDark: Bool, blursText: Bool) -> some View {
        modifier(SteadyInsets())
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .pageBackground()
            .modifier(ArtworkScrollEdges(blursText: blursText))
            .tint(.primary)
            .toolbarBackground(.hidden, for: .navigationBar)
            .modifier(DarkScheme(enabled: alwaysDark))
    }
}

/// Lets a page reach every edge, with room for the tab bar and the mini player that stays the same while they
/// shrink and grow. If it changed while the page bounces back to its top, the system would finish the bounce by
/// itself, and a photo that stretches with the page would come loose from the top of the screen.
private struct SteadyInsets: ViewModifier {
    @State private var bottom: CGFloat = 0

    func body(content: Content) -> some View {
        content.contentMargins(.bottom, bottom, for: .scrollContent)
            .ignoresSafeArea(.container, edges: .vertical)
            .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.bottom) { bottom = max(bottom, $0) }
    }
}

/// Keeps pages filled with a picture's colour dark in light mode, with the tab bar left light.
private struct DarkScheme: ViewModifier {
    @Environment(AppNavigation.self) private var navigation
    let enabled: Bool
    /// The app's appearance, read from above this page's own dark override.
    @Environment(\.colorScheme) private var appearance

    func body(content: Content) -> some View {
        // No branches: an artist's photo can arrive while the page is open, which mustn't start it over.
        let dark = enabled && !navigation.hasSidebar
        content.toolbarColorScheme(dark ? .dark : nil, for: .navigationBar)
            .environment(\.colorScheme, dark ? .dark : appearance)
            .toolbarColorScheme(dark && appearance == .light ? .light : nil, for: .tabBar)
    }
}

/// Applies `CoverPageBackground` only to pages that show the cover as a card.
private struct CoverBackground: ViewModifier {
    let cover: PageCover
    func body(content: Content) -> some View {
        switch cover {
        case .album(let id): content.modifier(CoverPageBackground(id: id))
        case .playlist(let ids): content.modifier(CoverPageBackground(id: ids.first))
        case .artist: content
        }
    }
}

/// Up to four covers split into one square: halves for two, a half and two quarters for three,
/// and a 2×2 grid for four.
struct ArtworkMosaic: View {
    let ids: [String]
    /// Pixel size requested for each quarter; a single cover asks for twice this.
    var tileSize = 600

    var body: some View {
        let ids = Array(ids.prefix(4))
        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
            switch ids.count {
            case 0: ArtworkView(id: nil, size: tileSize * 2, cornerRadius: 0, bordered: false)
            case 1: tile(ids[0], size: tileSize * 2)
            case 2:
                HStack(spacing: 0) {
                    tile(ids[0]); tile(ids[1])
                }
            case 3:
                HStack(spacing: 0) {
                    tile(ids[0])
                    VStack(spacing: 0) {
                        tile(ids[1]); tile(ids[2])
                    }
                }
            default:
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tile(ids[0]); tile(ids[1])
                    }
                    HStack(spacing: 0) {
                        tile(ids[2]); tile(ids[3])
                    }
                }
            }
        }
        .clipped()
    }

    /// Fills its slot with the cover, cropping the overflow so halves stay edge to edge.
    private func tile(_ id: String, size: Int? = nil) -> some View {
        Color.clear.overlay {
            ArtworkView(id: id, size: size ?? tileSize, cornerRadius: 0, bordered: false).aspectRatio(
                1, contentMode: .fill)
        }
        .clipped()
    }
}

/// The top of an album or playlist page, laid out like Apple Music: the cover as a card below the
/// navigation bar. The page behind it takes the cover's colour (see `CoverPageBackground`).
struct CoverHeaderView: View {
    /// A cover, or several for a split one.
    let ids: [String]
    /// Only the cover, for the wide layout, which places it itself.
    var card = false

    @ViewBuilder var body: some View {
        if card {
            framed
        } else {
            framed
                // About 65% of an iPhone's width, at most 280 points.
                .frame(maxWidth: 280)
                .padding(.horizontal, 68)
                // Clears the status bar and the navigation bar's buttons.
                .padding(.top, 127)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity)
        }
    }

    private var framed: some View {
        ArtworkMosaic(ids: ids)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                // A faint light outline, so the cover stands out on dark pages.
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.1))
            }
            .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
            .accessibilityHidden(true)
    }
}

/// Fills an album or playlist page with a colour taken from its cover, as Apple Music does on iPhone.
/// Beside the sidebar pages keep the plain background, as they do on iPad.
struct CoverPageBackground: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @Environment(AppNavigation.self) private var navigation
    let id: String?
    @State private var color: Color?

    func body(content: Content) -> some View {
        content
            .environment(\.appTheme, navigation.hasSidebar ? theme : theme.onCoverColor)
            .background { if !navigation.hasSidebar { (color ?? .black).ignoresSafeArea() } }
            .task(id: "\(store.sessionID):\(id ?? "")") {
                guard let id, let library = store.library,
                    let image = await store.artwork.image(id: id, library: library, size: 600)
                else {
                    color = nil
                    return
                }
                let value = await Task.detached(priority: .userInitiated) { CoverColor.page(from: image) }.value
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { color = value }
            }
    }
}

enum CoverColor {
    /// The colour around the photo's edges, mostly the lower ones, where it runs into an artist's page. For
    /// photos that come without a colour of their own.
    @concurrent static func edge(of image: UIImage) async -> PageColor? {
        let side = 24
        guard let pixels = image.pixels(side: side) else { return nil }
        var total = PageColor(red: 0, green: 0, blue: 0), weights = 0.0
        for y in 0..<side {
            for x in 0..<side where x < 2 || y < 2 || x >= side - 2 || y >= side - 2 {
                let offset = (y * side + x) * 4
                let r = Double(pixels[offset]) / 255, g = Double(pixels[offset + 1]) / 255
                let b = Double(pixels[offset + 2]) / 255
                // The difference between the channels is how colourful the pixel is.
                let weight = (0.25 + max(r, g, b) - min(r, g, b)) * (y >= side / 2 ? 1 : 0.5)
                total.red += r * weight
                total.green += g * weight
                total.blue += b * weight
                weights += weight
            }
        }
        return PageColor(red: total.red / weights, green: total.green / weights, blue: total.blue / weights)
    }

    /// The cover's background colour: the average of its outer edge, which is usually the backdrop
    /// the artwork sits on, darkened the way Apple Music does. Vivid edges keep more of their
    /// colour (a navy stays navy); pale or white edges become a dark slate; a black edge stays black.
    static func page(from image: UIImage) -> Color? {
        let side = 24
        guard let pixels = image.pixels(side: side) else { return nil }
        var total: (r: Double, g: Double, b: Double) = (0, 0, 0)
        var count = 0.0
        for y in 0..<side {
            for x in 0..<side where x < 2 || y < 2 || x >= side - 2 || y >= side - 2 {
                let offset = (y * side + x) * 4
                total.r += Double(pixels[offset])
                total.g += Double(pixels[offset + 1])
                total.b += Double(pixels[offset + 2])
                count += 1
            }
        }
        let average = UIColor(
            red: total.r / count / 255, green: total.g / count / 255, blue: total.b / count / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        let tinted = min(1, saturation * 1.5)
        return Color(hue: hue, saturation: tinted, brightness: min(brightness, 0.2 + 0.12 * tinted))
    }
}
