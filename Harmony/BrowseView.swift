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
            if folders.isEmpty {
                ContentUnavailableView {
                    Label("No linked folders", systemImage: "folder")
                } description: {
                    Text(
                        "Link a folder, such as your music folder in iCloud Drive, to browse it and play songs from where they are."
                    )
                } actions: {
                    Button("Link Folder…", action: link).buttonStyle(.borderedProminent).disabled(store.libraryBusy)
                }
            } else {
                List {
                    Section {
                        ForEach(folders) { LinkedFolderRow(folder: $0, unlinking: $unlinking) }
                    } footer: {
                        Text("Songs play from the folder; nothing is copied into Harmony or changed.")
                    }
                    .listRowBackground(theme.surface)
                    if store.importing || store.refreshingLibrary {
                        Section { LibraryProgressRow() }.listRowBackground(theme.surface)
                    }
                }
                .scrollIndicators(.never)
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
            "Unlink “\(unlinking?.name ?? "")”?",
            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
            titleVisibility: .visible, presenting: unlinking
        ) { folder in
            Button("Unlink Folder", role: .destructive) { store.unlinkFolder(folder.id) }
        } message: { _ in
            Text("Its songs are removed from Harmony and from your playlists. The files stay in the folder.")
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
                NavigationLink {
                    FolderBrowserView(folder: folder, path: "")
                } label: {
                    label(available: true)
                }
            } else {
                Button(action: reconnect) { label(available: false) }.buttonStyle(.plain)
            }
        }
        .contextMenu {
            if available {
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
        }
        .disabled(store.libraryBusy)
    }

    private func label(available: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: available ? "folder.fill" : "exclamationmark.triangle.fill")
                .font(.title2).foregroundStyle(available ? theme.accent : .orange).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                Text(detail(available: available)).font(.caption).foregroundStyle(theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func detail(available: Bool) -> String {
        guard available else { return "Can’t be opened. Tap to reconnect it." }
        var parts = [counted(store.songCount(inFolder: folder.id), "song")]
        if let scanned = folder.lastScan {
            parts.append("scanned \(scanned.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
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
    @Environment(\.appTheme) private var theme
    let folder: LinkedFolder
    /// The folder's path inside the linked folder; empty for the linked folder itself.
    let path: String

    var body: some View {
        let listing = store.folderListing(folder.id, at: path)
        let songs = store.songs(withIDs: listing.songIDs)
        Group {
            if listing.allSongIDs.isEmpty {
                ContentUnavailableView(
                    "No songs", systemImage: "folder",
                    description: Text("Songs added to this folder appear here after the next scan."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(listing.subfolders) { subfolder in
                            NavigationLink {
                                FolderBrowserView(folder: folder, path: subfolder.path)
                            } label: {
                                SubfolderRow(subfolder: subfolder)
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(theme.border).padding(.leading, 66)
                        }
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                            SongRow(song: song) { store.player.play(songs, at: index) }
                            Divider().overlay(theme.border).padding(.leading, 66)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background { NativeScrollToTop().frame(width: 0, height: 0) }
                }
                .scrollIndicators(.never)
            }
        }
        .navigationTitle(path.isEmpty ? folder.name : String(path.split(separator: "/").last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .pageBackground()
    }
}

private struct SubfolderRow: View {
    @Environment(\.appTheme) private var theme
    let subfolder: FolderListing.Subfolder

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(theme.accent)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(subfolder.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                Text(counted(subfolder.songCount, "song")).font(.caption).foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondary)
                .frame(width: 36)
        }
        .frame(minHeight: 44).padding(.vertical, 4).contentShape(Rectangle())
    }
}
