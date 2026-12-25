import SwiftUI
import UIKit

/// Finds the mini player on screen, so the full-screen player can grow out of it and shrink back into it.
@MainActor
@Observable
final class MiniPlayerAnchor {
    struct Place {
        let layout: Layout
        /// The glass bar and the cover inside it.
        let bar: CGRect
        let artwork: CGRect
        let style: UIUserInterfaceStyle
        /// Where a tap opens the player.
        @MainActor var title: CGRect {
            let end = layout.buttonsWidth
            return CGRect(
                x: bar.minX + layout.controlsWidth, y: bar.minY, width: bar.width - layout.controlsWidth - end,
                height: bar.height)
        }
    }

    /// The bar above the tabs on iPhone, or the floating one on iPad.
    @MainActor enum Layout {
        case bar, floating
        /// Where the title starts, or on iPad the buttons before it.
        var titleInset: CGFloat { self == .bar ? MiniPlayer.titleInset : 0 }
        var spacing: CGFloat { self == .bar ? MiniPlayer.spacing : 0 }
        var controlsWidth: CGFloat { self == .bar ? 0 : FloatingPlayer.controlsWidth }
        /// The buttons at the end.
        var buttonsWidth: CGFloat { self == .bar ? MiniPlayer.buttonsWidth : FloatingPlayerButtons.width }
    }
    private(set) var layout = Layout.bar
    /// Whether the player stands in for the floating bar, which is then hidden.
    private(set) var standsIn = false

    @ObservationIgnored private let probes = NSHashTable<UIView>.weakObjects()
    @ObservationIgnored private let bars = NSHashTable<UIView>.weakObjects()
    @ObservationIgnored private weak var hiddenBar: UIView?
    /// Hears when a finger touches the mini player's title and when it lifts.
    @ObservationIgnored var onPress: ((Bool) -> Void)?

    fileprivate func add(_ probe: UIView, isBar: Bool) { (isBar ? bars : probes).add(probe) }

    /// Finds out which of the bars is on screen.
    func update() {
        let layout: Layout = Self.visible(bars) == nil ? .bar : .floating
        if layout != self.layout { self.layout = layout }
    }

    func place(in view: UIView) -> Place? {
        update()
        guard let probe, let bar = bar(around: probe) else { return nil }
        return Place(
            layout: layout, bar: bar.convert(bar.bounds, to: nil), artwork: probe.convert(probe.bounds, to: nil),
            style: bar.traitCollection.userInterfaceStyle)
    }

    /// Hides the bar while the player stands in for it. Glass is drawn in full at any opacity but none.
    func hide() {
        show()
        update()
        if layout == .floating { return standsIn = true }
        guard let probe, let bar = bar(around: probe) else { return }
        bar.alpha = 0
        hiddenBar = bar
    }

    func show() {
        hiddenBar?.alpha = 1
        hiddenBar = nil
        if standsIn { standsIn = false }
    }

    private var probe: UIView? { Self.visible(probes) }

    private static func visible(_ views: NSHashTable<UIView>) -> UIView? {
        views.allObjects.first { $0.window != nil && !$0.bounds.isEmpty }
    }

    /// The outermost view that's no taller than a bar.
    private func bar(around probe: UIView) -> UIView? {
        if let bar = Self.visible(bars) { return bar }
        var bar: UIView?, view = probe.superview
        while let candidate = view, candidate.bounds.height <= probe.bounds.height + 32 {
            bar = candidate
            view = candidate.superview
        }
        return bar
    }
}

struct MiniPlayerProbe: UIViewRepresentable {
    let anchor: MiniPlayerAnchor
    /// Whether it's behind the whole floating bar instead of the cover.
    var isBar = false

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.add(view, isBar: isBar)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}
