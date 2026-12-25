import AVFoundation
import HarmonyCore
import UIKit

/// Plays a moving cover's clip over and over, without sound.
final class MotionVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var looper: AVPlayerLooper?
    private var player: AVQueuePlayer?
    private var readiness: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var inBackground = false
    private var url: URL?
    /// Called once there's a picture to show.
    var onReady: () -> Void = {}

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        videoLayer.videoGravity = .resizeAspectFill
        for (name, background) in [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.willEnterForegroundNotification, false),
        ] {
            notifications.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.inBackground = background
                        self?.update()
                    }
                })
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    isolated deinit {
        notifications.forEach(NotificationCenter.default.removeObserver)
        looper?.disableLooping()
        player?.pause()
    }

    var plays = false {
        didSet { if plays != oldValue { update() } }
    }

    func show(_ url: URL?) {
        guard url != self.url else { return }
        self.url = url
        readiness = nil
        looper?.disableLooping()
        looper = nil
        player?.pause()
        player = nil
        videoLayer.player = nil
        guard let url else { return }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        // The music goes on in the background, not the clip.
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        self.player = player
        videoLayer.player = player
        readiness = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in if self?.url == url { self?.onReady() } }
        }
        update()
    }

    private func update() {
        if plays, !inBackground { player?.play() } else { player?.pause() }
    }
}

/// A moving cover across the top of the player, which it fades into below. Its first frame shows until the clip
/// plays.
final class TallCoverView: UIView {
    let source: AlbumMotion.Clip
    private let still = UIImageView()
    let video = MotionVideoView()
    private let shade = GradientView()
    private let fade = GradientView()

    init(_ clip: MotionArtworkStore.Clip) {
        source = clip.source
        super.init(frame: .zero)
        still.image = clip.still
        still.contentMode = .scaleAspectFill
        still.clipsToBounds = true
        // Keeps the time and battery readable.
        shade.show([(0, UIColor(white: 0, alpha: 0.3)), (1, .clear)])
        fade.show([
            (0.62, .black), (0.76, UIColor(white: 0, alpha: 0.75)), (0.9, UIColor(white: 0, alpha: 0.25)), (1, .clear),
        ])
        for view in [still, video, shade] { addSubview(view) }
        mask = fade
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in [still, video, fade] { view.frame = bounds }
        shade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(110, bounds.height))
    }
}

private final class GradientView: UIView {
    override static var layerClass: AnyClass { CAGradientLayer.self }

    func show(_ stops: [(CGFloat, UIColor)]) {
        guard let layer = layer as? CAGradientLayer else { return }
        layer.colors = stops.map(\.1.cgColor)
        layer.locations = stops.map { NSNumber(value: $0.0) }
    }
}
