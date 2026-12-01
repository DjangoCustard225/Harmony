import SwiftUI
import HarmonyCore

struct SongFileActions: View {
    @Environment(AppStore.self) private var store
    let song: Song
    var body: some View {
        NavigationLink {
            TrackInfoView(song: song)
        } label: {
            Label("Track Info", systemImage: "info.circle")
        }
        Button("Remove from Harmony", systemImage: "trash", role: .destructive) { store.songRemovalRequest = song }
    }
}

extension View {
    /// Presents the prompts song menus ask for: naming a new playlist (`AppStore.newPlaylistRequest`)
    /// and confirming a removal (`AppStore.songRemovalRequest`). Menus can't present them, so attach
    /// this once per presentation layer, with `isActive: false` while another layer is on screen.
    func songPrompts(isActive: Bool = true) -> some View {
        modifier(SongPrompts(isActive: isActive))
    }
}

private struct SongPrompts: ViewModifier {
    @Environment(AppStore.self) private var store
    let isActive: Bool

    func body(content: Content) -> some View {
        @Bindable var store = store
        let removing = isActive ? store.songRemovalRequest : nil
        content
            .playlistNameAlert(
                "New Playlist", item: isActive ? $store.newPlaylistRequest : .constant(nil),
                initialName: { _ in "" }, confirmTitle: "Create"
            ) { songs, name in
                store.createPlaylist(name: name, songs: songs)
            }
            .confirmationDialog(
                "Remove “\(removing?.title ?? "")” from Harmony?",
                isPresented: Binding(
                    get: { removing != nil }, set: { if !$0 { store.songRemovalRequest = nil } }),
                titleVisibility: .visible, presenting: removing
            ) { song in
                Button("Remove from Harmony", role: .destructive) { store.removeSong(song) }
            } message: { song in
                Text(store.removalMessage(for: song))
            }
    }
}
