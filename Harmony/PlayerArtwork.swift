import SwiftUI
import UIKit

/// The player's artwork, which moves to the corner to make room for the queue or the lyrics.
struct PlayerArtwork: View {
    /// The small artwork beside the queue or lyrics.
    struct Corner: Equatable {
        let side: CGFloat
        /// From the middle of the large artwork to the middle of the small one.
        let offset: CGSize
    }

    let id: String?
    @Binding var image: UIImage?
    /// Deepens the shadow, as it does in Apple Music while the music plays.
    var raised = false
    /// The cover's moving version, played inside it.
    var video: URL?
    var plays = false
    /// Gives way to a moving cover that fills the screen behind it.
    var isCovered = false
    /// Where the artwork goes to make room for a panel.
    var corner = Corner(side: 0, offset: .zero)
    var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppStore.self) private var store

    private static let pixels = 1200

    private func cached(_ size: Int) -> UIImage? {
        id.flatMap { store.artwork.cachedImage(id: $0, size: size) }
    }

    var body: some View {
        GeometryReader { geometry in
            // The mini player's cover stands in while the first one loads.
            if let image = cached(Self.pixels) ?? image ?? cached(MiniPlayer.artworkPixels) {
                ArtworkStage(
                    image: image, video: video, plays: plays, isCovered: isCovered, raised: raised, corner: corner,
                    progress: isOpen ? 1 : 0
                )
                .animation(reduceMotion ? nil : NowPlayingView.spring, value: isOpen)
            } else {
                ArtworkPlaceholder()
                    .clipShape(RoundedRectangle(cornerRadius: Theme.playerArtworkCornerRadius, style: .continuous))
                    .scaleEffect(
                        isOpen ? corner.side / max(1, geometry.size.width) : 1
                    )
                    .offset(isOpen ? corner.offset : .zero)
                    .animation(reduceMotion ? nil : NowPlayingView.spring, value: isOpen)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: "\(store.sessionID):\(id ?? "")") { await load() }
    }

    /// The last song's cover stays until this one's is ready, unless that takes a while.
    private func load() async {
        guard let id, let library = store.library else {
            image = nil
            return
        }
        if let cached = cached(Self.pixels) {
            image = cached
            return
        }
        let waiting = Task {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            image = cached(MiniPlayer.artworkPixels)
        }
        defer { waiting.cancel() }
        let loaded = await store.artwork.image(id: id, library: library, size: Self.pixels)
        if !Task.isCancelled { image = loaded ?? cached(MiniPlayer.artworkPixels) }
    }

    /// Loads another song's cover ahead of time, so it's there as soon as the song starts.
    static func prepare(_ id: String?, in store: AppStore) async {
        guard let id, let library = store.library else { return }
        _ = await store.artwork.image(id: id, library: library, size: pixels)
    }
}

/// Animated by SwiftUI on its way to the corner, so it keeps step with the title. Its layout stays the same all
/// the way, which leaves little to do in each frame.
private struct ArtworkStage: View, @MainActor Animatable {
    let image: UIImage
    let video: URL?
    let plays: Bool
    let isCovered: Bool
    let raised: Bool
    let corner: PlayerArtwork.Corner
    /// From 0 for the large artwork to 1 for the small one.
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        ArtworkLayers(
            image: image, video: video, plays: plays, isCovered: isCovered, raised: raised, corner: corner,
            progress: progress)
    }
}

private struct ArtworkLayers: UIViewRepresentable {
    let image: UIImage
    let video: URL?
    let plays: Bool
    let isCovered: Bool
    let raised: Bool
    let corner: PlayerArtwork.Corner
    let progress: CGFloat

    func makeUIView(context: Context) -> PlayerArtworkView {
        let view = PlayerArtworkView()
        view.raise(raised, animated: false)
        view.cover(isCovered, animated: false)
        return view
    }

    func updateUIView(_ view: PlayerArtworkView, context: Context) {
        view.show(image)
        view.play(video, moving: plays)
        view.cover(isCovered, animated: true)
        view.move(to: corner, progress: progress)
        view.raise(raised, animated: true)
    }
}

/// The artwork itself, with its shadows.
final class PlayerArtworkView: UIView {
    /// Carries the artwork between the mini player and the full screen, inside another view.
    let carrier = UIView()
    let picture = UIImageView()
    private var motion: MotionVideoView?
    /// Hidden behind a moving cover that fills the screen, except on its way to or from the mini player.
    private var isCovered = false
    let shadows = UIView()
    private let low = PlayerArtworkView.shadow(opacity: 0.18, radius: 10, drop: 5)
    private let high = PlayerArtworkView.shadow(opacity: 0.32, radius: 24, drop: 14)
    /// The low shadow as it looks around the small artwork, whose own size would make it faint.
    private let far = UIView()
    private let near = PlayerArtworkView.shadow(opacity: 0.18, radius: 10, drop: 5)
    private var raised = false
    private(set) var progress: CGFloat = 0
    private var corner = PlayerArtwork.Corner(side: 0, offset: .zero)

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = Theme.playerArtworkCornerRadius
        picture.layer.cornerCurve = .continuous
        addSubview(carrier)
        for view in [shadows, picture] { carrier.addSubview(view) }
        for view in [far, near] { shadows.addSubview(view) }
        for view in [low, high] { far.addSubview(view) }
        near.alpha = 0
        high.alpha = 0
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func shadow(opacity: Float, radius: CGFloat, drop: CGFloat) -> UIView {
        let view = UIView()
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = opacity
        view.layer.shadowRadius = radius
        view.layer.shadowOffset = CGSize(width: 0, height: drop)
        return view
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard carrier.bounds.size != bounds.size || carrier.superview === self else { return }
        // Not `frame`, which is undefined while it's scaled.
        carrier.bounds = CGRect(origin: .zero, size: bounds.size)
        let outline = UIBezierPath(roundedRect: carrier.bounds, cornerRadius: Theme.playerArtworkCornerRadius)
        for view in [shadows, far, low, high, near, picture] { view.frame = carrier.bounds }
        motion?.frame = picture.bounds
        for view in [low, high] { view.layer.shadowPath = outline.cgPath }
        fitShadow()
        place()
    }

    /// Where the carrier belongs while nothing else moves it: the whole place, the corner or on the way.
    var restingScale: CGFloat { 1 + (cornerScale - 1) * progress }
    var restingCenter: CGPoint {
        CGPoint(x: bounds.midX + corner.offset.width * progress, y: bounds.midY + corner.offset.height * progress)
    }
    private var cornerScale: CGFloat { max(0.01, corner.side / max(1, bounds.width)) }

    func move(to corner: PlayerArtwork.Corner, progress: CGFloat) {
        guard corner != self.corner || progress != self.progress else { return }
        self.progress = progress
        if corner != self.corner {
            self.corner = corner
            fitShadow()
        }
        place()
    }

    /// Makes the small artwork's shadow as large as it needs to be to look right once it's scaled down.
    private func fitShadow() {
        let scale = cornerScale, radius = Theme.playerArtworkCornerRadius / scale
        near.layer.shadowRadius = 10 / scale
        near.layer.shadowOffset = CGSize(width: 0, height: 5 / scale)
        near.layer.shadowPath = UIBezierPath(roundedRect: carrier.bounds, cornerRadius: radius).cgPath
    }

    private func place() {
        far.alpha = 1 - progress
        near.alpha = progress
        guard carrier.superview === self else { return }
        carrier.center = restingCenter
        carrier.transform = CGAffineTransform(scaleX: restingScale, y: restingScale)
        // The corners look the same at every size.
        picture.layer.cornerRadius = Theme.playerArtworkCornerRadius / restingScale
    }

    /// Takes the artwork back once it has arrived.
    func land() {
        shadows.alpha = 1
        addSubview(carrier)
        if isCovered { UIView.animate(withDuration: 0.3) { self.carrier.alpha = 0 } }
        place()
        setNeedsLayout()
    }

    /// Shows the artwork itself for its flight to or from the mini player.
    func takeOff() {
        guard carrier.alpha < 1 else { return }
        UIView.animate(withDuration: 0.12, delay: 0, options: .beginFromCurrentState) { self.carrier.alpha = 1 }
    }

    func cover(_ covered: Bool, animated: Bool) {
        guard covered != isCovered else { return }
        isCovered = covered
        guard carrier.superview === self else { return }
        // Once the moving cover is there, or before it has gone.
        UIView.animate(
            withDuration: animated ? (covered ? 0.2 : 0.12) : 0, delay: animated && covered ? 0.3 : 0,
            options: .beginFromCurrentState
        ) {
            self.carrier.alpha = covered ? 0 : 1
        }
    }

    /// Plays the cover's moving version over it once that's ready.
    func play(_ url: URL?, moving: Bool) {
        guard let url else {
            motion?.removeFromSuperview()
            motion = nil
            return
        }
        let view = motion ?? MotionVideoView()
        if motion == nil {
            motion = view
            view.frame = picture.bounds
            view.alpha = 0
            view.onReady = { [weak view] in UIView.animate(withDuration: 0.3) { view?.alpha = 1 } }
            picture.addSubview(view)
        }
        view.show(url)
        view.plays = moving
    }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        if picture.image != nil, window != nil {
            let fade = CATransition()
            fade.duration = 0.25
            picture.layer.add(fade, forKey: "cover")
        }
        picture.image = image
    }

    func raise(_ raised: Bool, animated: Bool) {
        guard raised != self.raised else { return }
        self.raised = raised
        if animated {
            low.fade(to: raised ? 0 : 1, over: 0.35, .easeInEaseOut)
            high.fade(to: raised ? 1 : 0, over: 0.35, .easeInEaseOut)
        } else {
            low.alpha = raised ? 0 : 1
            high.alpha = raised ? 1 : 0
        }
    }
}
