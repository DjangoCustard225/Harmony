import SwiftUI
import UIKit

/// Finds the mini player on screen, so the full-screen player can grow out of it and shrink back into it.
@MainActor
final class MiniPlayerAnchor {
    struct Place {
        /// The glass bar and the cover inside it.
        let bar: CGRect
        let artwork: CGRect
        let style: UIUserInterfaceStyle
    }

    private let probes = NSHashTable<UIView>.weakObjects()
    private weak var hiddenBar: UIView?
    /// Hears when a finger touches the mini player's title and when it lifts.
    var onPress: ((Bool) -> Void)?

    fileprivate func add(_ probe: UIView) { probes.add(probe) }

    func place(in view: UIView) -> Place? {
        guard let probe, let bar = bar(around: probe) else { return nil }
        return Place(
            bar: bar.convert(bar.bounds, to: nil), artwork: probe.convert(probe.bounds, to: nil),
            style: bar.traitCollection.userInterfaceStyle)
    }

    /// Hides the bar while the player stands in for it. Glass is drawn in full at any opacity but none.
    func hide() {
        show()
        guard let probe, let bar = bar(around: probe) else { return }
        bar.alpha = 0
        hiddenBar = bar
    }

    func show() {
        hiddenBar?.alpha = 1
        hiddenBar = nil
    }

    private var probe: UIView? {
        probes.allObjects.first { $0.window != nil && !$0.bounds.isEmpty }
    }

    /// The outermost view that's no taller than a bar.
    private func bar(around probe: UIView) -> UIView? {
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

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.add(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}
