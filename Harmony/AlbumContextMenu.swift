import SwiftUI
import UIKit
import HarmonyCore

/// An album card's long-press menu, laid over the card. Tapping the lifted preview opens the album,
/// as in Apple Music; SwiftUI's `contextMenu` can only close the menu on that tap, so this uses
/// UIKit's menu interaction. A plain tap on the card opens the album too.
struct AlbumContextMenu: UIViewRepresentable {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    let album: Album
    let open: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        view.addGestureRecognizer(
            UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.menu = self }

    @MainActor final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var menu: AlbumContextMenu?

        @objc func tapped() { menu?.open() }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let menu else { return nil }
            return UIContextMenuConfiguration(
                identifier: nil, previewProvider: { menu.previewController() },
                actionProvider: { _ in menu.actions() })
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionCommitAnimating
        ) {
            animator.preferredCommitStyle = .dismiss
            let open = menu?.open
            animator.addCompletion { open?() }
        }
    }

    private func previewController() -> UIViewController {
        // Hosted outside the SwiftUI hierarchy, so hand it what the artwork needs.
        let controller = UIHostingController(
            rootView: AlbumPreview(album: album).environment(store).environment(\.appTheme, theme))
        controller.view.backgroundColor = .clear
        controller.preferredContentSize = controller.sizeThatFits(
            in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        return controller
    }

    /// The same items as `SongCollectionActions` and `AddToPlaylistMenu`, built for UIKit.
    private func actions() -> UIMenu {
        let store = store
        let open = open
        let songs = store.album(album.id)?.songs ?? album.songs
        let player = store.player
        func action(_ title: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) -> UIAction {
            UIAction(
                title: title, image: UIImage(systemName: symbol), attributes: songs.isEmpty ? .disabled : []
            ) { _ in run() }
        }
        var items: [UIMenuElement] = [
            UIAction(title: "Go to Album", image: UIImage(systemName: "info.circle")) { _ in open() },
            UIMenu(
                options: .displayInline,
                children: [
                    action("Play", "play.fill") { player.play(songs) },
                    action("Shuffle", "shuffle") { player.shuffle(songs) },
                    action("Play Next", "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) },
                    action("Add to Queue", "text.badge.plus") { player.addToQueue(songs) },
                ]),
        ]
        if !songs.isEmpty {
            let playlists = store.playlists.reversed().map { playlist in
                UIAction(title: playlist.name, image: UIImage(systemName: "music.note.list")) { _ in
                    store.addToPlaylist(songs, playlist)
                }
            }
            items.append(
                UIMenu(
                    title: "Add to Playlist", image: UIImage(systemName: "music.note.list"),
                    children: [
                        action("New Playlist…", "plus") { store.newPlaylistRequest = songs },
                        UIMenu(options: .displayInline, children: playlists),
                    ]))
        }
        return UIMenu(children: items)
    }
}
