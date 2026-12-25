import AVFoundation
import SwiftUI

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

/// A moving cover across the top of the player, which it fades into below.
struct MotionBackdrop: View {
    let url: URL
    /// The clip's first frame, for until it's drawn.
    let still: UIImage
    let plays: Bool
    let isShown: Bool
    @Binding var isReady: Bool

    var body: some View {
        MotionVideo(url: url, plays: plays) { isReady = true }
            .background { Image(uiImage: still).resizable().scaledToFill() }
            .clipped()
            .overlay(alignment: .top) {
                // Keeps the time and battery readable.
                LinearGradient(colors: [.black.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 110)
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.62), .init(color: .black.opacity(0.75), location: 0.76),
                        .init(color: .black.opacity(0.25), location: 0.9), .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct MotionVideo: UIViewRepresentable {
    let url: URL
    let plays: Bool
    let onReady: () -> Void

    func makeUIView(context: Context) -> MotionVideoView { MotionVideoView() }
    func updateUIView(_ view: MotionVideoView, context: Context) {
        view.onReady = onReady
        view.show(url)
        view.plays = plays
    }
}
