import SwiftUI
import HarmonyCore

/// The Browse tab: linked folders, such as a music folder in iCloud Drive, opened like folders in
/// Files to play songs from where they are.
struct BrowseView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    @State private var unlinking: LinkedFolder?

    var body: some View {
        let folders = store.linkedFolders
        Group {
            if !store.isLibraryLoaded {
                LibraryLoadingIndicator()
            } else if folders.isEmpty {
                ContentUnavailableView {
                    Label("No Linked Folders", systemImage: "folder")
                } description: {
                    Text(
                        "Link a folder, such as one in iCloud Drive, to play its songs from where they are. New songs in it show up in your library."
                    )
                } actions: {
                    Button("Link Folder", systemImage: "folder.badge.plus", action: link)
                        .buttonStyle(.glass).controlSize(.large).padding(.top, 8)
                        .disabled(store.libraryBusy)
                }
            } else {
                List {
                    Section("Linked Folders") {
                        ForEach(folders) { LinkedFolderRow(folder: $0, unlinking: $unlinking) }
                    }
                    .listRowBackground(theme.surface)
                    if store.showsLibraryProgress {
                        Section { LibraryProgressRow() }.listRowBackground(theme.surface)
                    }
                }
                .scrollIndicators(.never).steadyBottom()
            }
        }
        .navigationTitle("Browse")
        .toolbar {
            if !folders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Link Folder", systemImage: "folder.badge.plus", action: link).disabled(store.libraryBusy)
                }
            }
        }
        .pageBackground()
        .confirmationDialog(
            "Unlink “\(unlinking?.name ?? "")”?", isPresented: $unlinking.isPresent(),
            titleVisibility: .visible, presenting: unlinking
        ) { folder in
            Button("Unlink Folder", role: .destructive) { store.unlinkFolder(folder.id) }
        } message: { _ in
            Text("Its songs leave Harmony, but the files stay in the folder. Link it again to bring them back.")
        }
    }

    private func link() {
        store.reconnectingFolderID = nil
        store.importMode = .link
    }
}

/// A linked folder: opens it, or offers to reconnect it when it can't be opened. Its other
/// actions are in the row's context menu.
private struct LinkedFolderRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appTheme) private var theme
    let folder: LinkedFolder
    @Binding var unlinking: LinkedFolder?

    var body: some View {
        let available = store.isFolderAvailable(folder.id)
        Group {
            if available {
                NavigationLink(value: LibraryPage.folder(folder, path: "")) {
                    label(available: true)
                }
            } else {
                Button(action: reconnect) { label(available: false) }.buttonStyle(.plain)
            }
        }
        .artworkMenu(inList: true) {
            if available {
                GoToButton(title: "Go to Folder", page: .folder(folder, path: ""))
                Button("Rescan", systemImage: "arrow.clockwise") { Task { await store.rescanFolder(folder.id) } }
            } else {
                Button("Reconnect…", systemImage: "link", action: reconnect)
            }
            if !folder.hidden.isEmpty {
                Button("Show \(counted(folder.hidden.count, "Removed Song"))", systemImage: "eye") {
                    Task { await store.showHiddenSongs(inFolder: folder.id) }
                }
            }
            Button("Unlink", systemImage: "folder.badge.minus", role: .destructive) { unlinking = folder }
        } preview: {
            FolderPreview(name: folder.name) { store.songIDs(inFolder: folder.id) }
        }
        .disabled(store.libraryBusy)
    }

    private func label(available: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: available ? "folder.fill" : "exclamationmark.triangle.fill")
                .font(.title2).foregroundStyle(available ? theme.accent : .orange).frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name).font(.rowTitle).foregroundStyle(.primary).lineLimit(1)
                Text(detail(available: available)).font(.rowDetail).foregroundStyle(theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func detail(available: Bool) -> String {
        guard available else { return "Tap to reconnect" }
        let songs = counted(store.songCount(inFolder: folder.id), "song")
        let left = store.downloadsLeft(inFolder: folder.id)
        return left > 0 ? "\(songs) · \(left.formatted()) downloading" : songs
    }

    private func reconnect() {
        store.reconnectingFolderID = folder.id
        store.importMode = .link
    }
}

/// One folder inside a linked folder: the folders in it, then its songs. Tapping a song plays
/// this folder's songs from there.
struct FolderBrowserView: View {
    @Environment(AppStore.self) private var store
    let folder: LinkedFolder
    /// The folder's path inside the linked folder; empty for the linked folder itself.
    let path: String
    @State private var listing: FolderListing?

    var body: some View {
        Group {
            if let listing, listing.isEmpty {
                ContentUnavailableView("No Songs", systemImage: "folder")
            } else if let listing {
                let songs = store.songs(withIDs: listing.songIDs)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(listing.subfolders) { subfolder in
                            NavigationLink(value: LibraryPage.folder(folder, path: subfolder.path)) {
                                SubfolderRow(subfolder: subfolder)
                            }
                            .buttonStyle(CardButtonStyle(dims: false))
                            .artworkMenu {
                                GoToButton(title: "Go to Folder", page: .folder(folder, path: subfolder.path))
                                SubfolderMenuItems(subfolder: subfolder)
                            } preview: {
                                FolderPreview(name: subfolder.name) { subfolder.songIDs }
                            }
                            RowDivider(inset: SongRow.dividerInset)
                        }
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                            SongRow(song: song) { store.player.play(songs, at: index) }
                            RowDivider(inset: SongRow.dividerInset)
                        }
                    }
                    .scrollPageContent()
                }
                .scrollIndicators(.never).steadyBottom()
            } else {
                LibraryLoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: store.libraryRevision) {
            let value = await store.folderListing(folder.id, at: path)
            if !Task.isCancelled { listing = value }
        }
        .navigationTitle(path.isEmpty ? folder.name : String(path.split(separator: "/").last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .collectionMenu("Folder actions", songs: listing.map { store.songs(withIDs: $0.allSongIDs) } ?? [])
        .pageBackground()
    }
}

/// A view of its own, so the folder's songs are only gathered once the menu opens, not for every row.
private struct SubfolderMenuItems: View {
    @Environment(AppStore.self) private var store
    let subfolder: FolderListing.Subfolder
    var body: some View { SongCollectionActions(songs: store.songs(withIDs: subfolder.songIDs)) }
}

private struct SubfolderRow: View {
    @Environment(\.appTheme) private var theme
    let subfolder: FolderListing.Subfolder

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(theme.accent)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 1) {
                Text(subfolder.name).font(.rowTitle).foregroundStyle(.primary).lineLimit(2)
                Text(counted(subfolder.songIDs.count, "song")).font(.rowDetail).foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondary)
                .frame(width: 36)
        }
        .frame(minHeight: 44).padding(.vertical, 4).contentShape(Rectangle())
    }
}
