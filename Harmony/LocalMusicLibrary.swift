import AVFoundation
import CryptoKit
import UIKit
import HarmonyCore

enum MusicImportResult {
    case added
    /// The library already has a song with the same contents.
    case duplicate
    /// As `duplicate`, and the file in Harmony's folder was deleted.
    case removedCopy
}

struct MetadataRefreshResult {
    var changed = false
    var failures: [String] = []
}

/// What Harmony keeps from a song's file.
private struct FileContents: Sendable {
    let metadata: TrackMetadata
    let artwork: Data?
}

/// A song's file, read and ready to be added.
private struct PreparedFile: Sendable {
    let fingerprint: FileFingerprint
    /// Nil when the library already had a file with the same contents.
    let contents: FileContents?
}

/// A picked file in its place in Harmony's folder.
private struct StagedFile: Sendable {
    let id = UUID().uuidString
    let url: URL
    let filename: String
    let originalFilename: String
    /// Whether it's a copy Harmony made, which is deleted again when it isn't added.
    let isCopy: Bool
    let prepared: PreparedFile
}

/// A song the launch-time metadata check may need to reread.
private struct MetadataCheck: Sendable {
    let track: LocalTrack
    let url: URL
    let needsMetadata: Bool
    let artwork: URL?
    var artworkMissing = false
    /// Looks at the files; nil when the song's file is gone or nothing needs doing.
    func checked() -> MetadataCheck? {
        var check = self
        check.artworkMissing = artwork.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
        guard needsMetadata || check.artworkMissing, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return check
    }
}

struct FolderSyncResult {
    var added = 0
    var duplicates = 0
    /// iCloud songs asked to download; they're added by a later scan.
    var downloading = 0
    var removed: [LocalTrack] = []
    var failures: [String] = []
    /// Songs whose files were moved or renamed inside the folder.
    var moved = 0
}

/// Owns imported copies, and indexes linked folders where they are. Imported songs never depend on
/// a provider URL; linked songs need their folder, which is reopened from a bookmark at launch.
@MainActor
final class LocalMusicLibrary {
    private let root: URL
    private var manifest: URL { LibraryLocations.index }
    /// Where a cover saved from a song's tags is. Covers are kept apart from the music, so Files
    /// shows only songs in Harmony's folder.
    private nonisolated func artworkFile(_ name: String) -> URL {
        LibraryLocations.artwork.appendingPathComponent(name)
    }
    /// When the index was last written, and whether changes made since are waiting for `flush()`.
    private var lastSaved = Date.distantPast
    private var unsaved = false
    /// The latest write, which runs after the one before it; see `write()`.
    private var writing: Task<Void, Never>?
    private var writeGeneration = 0
    /// Covers being deleted. New ones wait for it, since a song that comes back uses the same name.
    private var deletingArtwork: Task<Void, Never>?
    /// Told when writing the index fails. The changes stay in memory and the next save retries.
    var onSaveFailure: (@MainActor (Error) -> Void)?
    /// Linked folders by ID, with security-scoped access held for as long as the app runs.
    private var folderURLs: [String: URL] = [:]
    private(set) var index: LocalLibraryIndex {
        // Folder changes, such as a rescan's time, leave the songs' lookup table as it is. Asking for
        // `oldValue` here would copy the whole library each time a song is added.
        didSet { if index.tracksVersion != savedLookup?.version { savedLookup = nil } }
    }
    private var savedLookup: TrackLookup?
    /// Songs are looked up per cover, per play and per import, so the table is made once per change.
    private var lookup: TrackLookup {
        if let savedLookup { return savedLookup }
        let value = TrackLookup(index)
        savedLookup = value
        return value
    }
    func track(_ id: String) -> LocalTrack? { lookup.track(id, in: index) }
    /// Artwork content hashes by song ID, so identical covers saved per song compare equal.
    private var artworkKeys: [String: String] = [:]

    /// A saved library as read from disk, before it's opened on the main actor.
    struct Stored: Sendable {
        let index: LocalLibraryIndex
        /// Copies kept by older versions were dropped, so the file should be written again.
        let compacted: Bool
    }
    /// Reads the saved index. Decoding a large library takes a while, so this runs off the main thread.
    /// Call `LibraryLocations.moveSavedData()` first.
    nonisolated static func read() throws -> Stored {
        LibraryLocations.moveSavedArtwork()
        let manifest = LibraryLocations.index
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            return Stored(index: LocalLibraryIndex(), compacted: false)
        }
        var index = try JSONDecoder().decode(LocalLibraryIndex.self, from: Data(contentsOf: manifest))
        let compacted = index.compact()
        return Stored(index: index, compacted: compacted)
    }
    init(_ stored: Stored) {
        root = LibraryLocations.music
        index = stored.index
        if stored.compacted { write() }
    }

    private enum SaveTiming {
        case now
        /// While adding many songs: at most every few seconds, since each write encodes the whole
        /// library. `flush()` writes what's left.
        case batched
        /// For changes that are cheap to lose, such as when a folder was last scanned: written with
        /// the next save, or by `flush()` when the app leaves the foreground.
        case later
    }
    /// Updates the index and writes it off the main thread.
    private func save(_ value: LocalLibraryIndex, _ timing: SaveTiming = .now) {
        index = value
        save(timing)
    }
    /// Writes the index after it was changed in place, which spares copying it for a single song.
    private func save(_ timing: SaveTiming) {
        unsaved = true
        switch timing {
        case .now: write()
        case .batched: if Date().timeIntervalSince(lastSaved) >= 3 { write() }
        case .later: break
        }
    }
    /// Writes changes left by batched and later saves.
    func flush() {
        if unsaved { write() }
    }
    /// Waits for writes already started, for example before the app is suspended.
    func waitForWrites() async {
        var current = writing
        while let task = current {
            await task.value
            current = writing == task ? nil : writing
        }
    }
    /// Encodes and writes the index on a background thread. Writes run in order, and one that a
    /// newer save replaces before it starts is skipped, since the newer one writes the same changes.
    private func write() {
        unsaved = false
        lastSaved = Date()
        writeGeneration += 1
        let generation = writeGeneration
        let previous = writing
        let manifest = manifest
        writing = Task {
            await previous?.value
            guard generation == writeGeneration else { return }
            let value = index
            do {
                try await Task.detached(priority: .utility) {
                    try JSONEncoder().encode(value).write(to: manifest, options: .atomic)
                }.value
            } catch {
                unsaved = true
                onSaveFailure?(error)
            }
        }
    }

    // MARK: Linked folders

    /// True until the bookmarks have been resolved, so folders don't flash as unavailable at launch.
    func isAvailable(_ folderID: String) -> Bool { !foldersOpened || folderURLs[folderID] != nil }

    /// Where a song's file lives, or nil when its linked folder can't be opened.
    func url(for track: LocalTrack) -> URL? { Self.url(for: track, root: root, folders: folderURLs) }

    private nonisolated static func url(for track: LocalTrack, root: URL, folders: [String: URL]) -> URL? {
        guard let folderID = track.folderID else { return root.appendingPathComponent(track.filename) }
        return folders[folderID]?.appendingPathComponent(track.filename)
    }

    /// "Harmony" for imported copies, or the linked folder and path.
    func location(of track: LocalTrack) -> String {
        guard let folderID = track.folderID else { return "Harmony" }
        return "\(index.folder(folderID)?.name ?? "Linked folder")/\(track.filename)"
    }

    private(set) var foldersOpened = false
    private var opening: Task<Void, Never>?

    /// Reopens linked folders from their bookmarks. Resolving a bookmark asks the Files provider, which
    /// can block for seconds (iCloud Drive), so it never runs on the main thread or during launch.
    func openLinkedFolders() async {
        if foldersOpened { return }
        if let opening {
            await opening.value
            return
        }
        let folders = index.folders
        let task = Task {
            let results = await Self.waiting { Self.resolve(folders) }
            var updated = index
            // A folder unlinked while its bookmark resolved stays closed.
            for result in results where index.folder(result.folder.id) != nil {
                folderURLs[result.folder.id] = result.url
                if let renewed = result.renewed { updated.updateFolder(renewed) }
            }
            if updated.folders != index.folders { save(updated) }
            foldersOpened = true
        }
        opening = task
        await task.value
        opening = nil
    }

    private struct ResolvedFolder: Sendable {
        let folder: LinkedFolder
        let url: URL
        let renewed: LinkedFolder?
    }

    private nonisolated static func resolve(_ folders: [LinkedFolder]) -> [ResolvedFolder] {
        var results: [ResolvedFolder] = []
        for folder in folders {
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            else { continue }
            let access = url.startAccessingSecurityScopedResource()
            guard access || FileManager.default.isReadableFile(atPath: url.path) else { continue }
            var renewed: LinkedFolder?
            // A renamed or moved folder still resolves; refresh its bookmark and name.
            if stale || folder.name != url.lastPathComponent, let bookmark = try? url.bookmarkData() {
                var value = folder
                value.bookmark = bookmark
                value.name = url.lastPathComponent
                renewed = value
            }
            results.append(ResolvedFolder(folder: folder, url: url, renewed: renewed))
        }
        return results
    }

    /// Links a folder the user picked. Picking an already linked folder, or reconnecting one with
    /// `replacing`, keeps its songs.
    func link(_ url: URL, replacing id: String? = nil) throws -> LinkedFolder {
        if url.standardizedFileURL.resolvingSymlinksInPath() == root.standardizedFileURL.resolvingSymlinksInPath()
            || MusicFolderScan.relativePath(of: url, in: root) != nil
        {
            throw LocalLibraryError.ownFolder
        }
        let access = url.startAccessingSecurityScopedResource()
        do {
            let bookmark = try url.bookmarkData()
            let target = url.standardizedFileURL.resolvingSymlinksInPath()
            let existing =
                id.flatMap(index.folder)
                ?? index.folders.first { folder in
                    folderURLs[folder.id].map { $0.standardizedFileURL.resolvingSymlinksInPath() == target } ?? false
                }
            var folder = existing ?? LinkedFolder(name: url.lastPathComponent, bookmark: bookmark)
            folder.bookmark = bookmark
            folder.name = url.lastPathComponent
            var updated = index
            updated.addFolder(folder)
            save(updated)
            if let previous = folderURLs[folder.id], previous != url { previous.stopAccessingSecurityScopedResource() }
            folderURLs[folder.id] = url
            return folder
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Unlinks a folder and forgets its songs. The folder and its files aren't touched.
    func unlink(_ id: String) throws -> [LocalTrack] {
        var updated = index
        let removed = updated.removeFolder(id)
        save(updated)
        folderURLs.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        deleteArtwork(of: removed)
        return removed
    }

    /// Lets songs removed from Harmony come back on the next scan.
    func showHidden(in id: String) throws {
        guard var folder = index.folder(id) else { return }
        folder.hidden = []
        folder.skipped = []
        var updated = index
        updated.updateFolder(folder)
        save(updated)
    }

    /// Brings the index in line with a linked folder: adds new files, follows moved or renamed ones
    /// (matched by content, so playlists keep them), and drops songs whose files are gone.
    func syncFolder(_ id: String, progress: (String) -> Void) async throws -> FolderSyncResult {
        guard let folder = index.folder(id) else { return FolderSyncResult() }
        guard let directory = folderURLs[id] else { throw LocalLibraryError.folderUnavailable(folder.name) }
        progress("Scanning \(folder.name)…")
        // Working out thousands of paths and asking for downloads takes a while too, so it's done there as well.
        let (warnings, downloading, paths) = try await Self.coordinatedRead(directory) { found in
            let scan = try MusicFolderScan.scan(found)
            let downloading = scan.placeholders.count {
                (try? FileManager.default.startDownloadingUbiquitousItem(at: $0)) != nil
            }
            return (
                scan.warnings, downloading,
                scan.files.compactMap { MusicFolderScan.relativePath(of: $0, in: directory) }
            )
        }
        var result = FolderSyncResult()
        result.failures = warnings
        result.downloading = downloading
        let current = index
        let changes = await Task.detached(priority: .userInitiated) {
            LinkedFolderChanges(folderID: id, scanned: paths, index: current)
        }.value
        var missing = changes.missing
        var skipped: [String] = []
        let known = knownContents
        await Self.inOrder(changes.added) { path in
            try await Self.prepare(directory.appendingPathComponent(path), known: known)
        } each: { position, prepared in
            let path = changes.added[position], file = directory.appendingPathComponent(path)
            progress("Adding \(position + 1) of \(changes.added.count) from \(folder.name)…")
            do {
                let prepared = try prepared.get()
                if let source = LinkedFolderChanges.moveSource(for: prepared.fingerprint, among: missing) {
                    missing.removeAll { $0.id == source.id }
                    index.replace([source.moved(to: path)])
                    save(.batched)
                    result.moved += 1
                    return
                }
                // A song from a folder that was unlinked and linked again keeps its old ID.
                let added = try await addTrack(
                    id: index.retiredID(for: prepared.fingerprint) ?? UUID().uuidString, file: file, filename: path,
                    originalFilename: file.lastPathComponent, prepared: prepared, folderID: id)
                switch added {
                case .added: result.added += 1
                case .duplicate, .removedCopy:
                    result.duplicates += 1
                    skipped.append(path)
                }
            } catch {
                result.failures.append("\(path): \(error.localizedDescription)")
            }
        }
        // A folder that reads as empty while it still has songs is more likely unreachable than
        // emptied; keep the songs rather than wiping them.
        if paths.isEmpty && !index.tracks(inFolder: id).isEmpty {
            result.failures.insert(
                "\(folder.name) looks empty, so no songs were removed. Unlink it in Browse to remove them.", at: 0)
            missing = []
        }
        var updated = index
        updated.remove(Set(missing.map(\.id)))
        if var scanned = updated.folder(id) {
            scanned.lastScan = Date()
            // Removing missing songs above may have cleared the list; paths no longer present are dropped.
            let present = Set(paths)
            scanned.skipped = scanned.skipped.filter(present.contains) + skipped
            updated.updateFolder(scanned)
        }
        // A rescan that changed no songs only records when it ran, which needn't be written now.
        let changedSongs = !missing.isEmpty || result.added > 0 || result.moved > 0
        save(updated, changedSongs ? .now : .later)
        deleteArtwork(of: missing)
        result.removed = missing
        return result
    }

    /// Deletes covers off the main thread: unlinking a folder can drop thousands at once.
    private func deleteArtwork(of tracks: [LocalTrack]) {
        let files = tracks.compactMap(\.artworkFilename).map(artworkFile)
        guard !files.isEmpty else { return }
        let previous = deletingArtwork
        deletingArtwork = Task.detached(priority: .utility) {
            await previous?.value
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Adds files the user picked, or ones already in Harmony's folder, and reports each in order.
    func importFiles(_ urls: [URL], each: (Int, Result<MusicImportResult, Error>) -> Void) async {
        let known = knownContents, root = root
        await Self.inOrder(urls) {
            try await Self.stage($0, in: root, known: known)
        } each: { position, staged in
            do { each(position, .success(try await add(staged.get()))) } catch { each(position, .failure(error)) }
        }
    }

    /// Copies a file into Harmony's folder and reads it. App-owned temporary copies (from the Files
    /// picker or another app's "Open in") are moved instead, and are never left behind. Files already
    /// in the folder stay where they are.
    private nonisolated static func stage(_ source: URL, in root: URL, known: Set<String>) async throws -> StagedFile {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        if let filename = MusicFolderScan.relativePath(of: source, in: root) {
            return StagedFile(
                url: source, filename: filename, originalFilename: source.lastPathComponent, isCopy: false,
                prepared: try await prepare(source, known: known))
        }
        let temporary = isAppOwnedTemporary(source)
        defer { if temporary { try? FileManager.default.removeItem(at: source) } }
        let filename = UUID().uuidString + "." + source.pathExtension.lowercased()
        let copy = root.appendingPathComponent(filename)
        do {
            if !temporary || (try? FileManager.default.moveItem(at: source, to: copy)) == nil {
                try await coordinatedRead(source) { try FileManager.default.copyItem(at: $0, to: copy) }
            }
            return StagedFile(
                url: copy, filename: filename, originalFilename: source.lastPathComponent, isCopy: true,
                prepared: try await prepare(copy, known: known))
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    private func add(_ staged: StagedFile) async throws -> MusicImportResult {
        var committed = false
        defer { if staged.isCopy, !committed { try? FileManager.default.removeItem(at: staged.url) } }
        if !staged.isCopy {
            if index.tracks.contains(where: { $0.folderID == nil && $0.filename == staged.filename }) {
                return .duplicate
            }
            // A byte-identical copy of a song already in the library is deleted, but only when the kept
            // copy is Harmony's own and still on disk. A copy that only exists in a linked folder would
            // be lost if that folder were unlinked.
            if let original = track(matching: staged.prepared.fingerprint) {
                if original.folderID == nil,
                    FileManager.default.fileExists(atPath: root.appendingPathComponent(original.filename).path)
                {
                    try FileManager.default.removeItem(at: staged.url)
                    return .removedCopy
                }
                return .duplicate
            }
        }
        let result = try await addTrack(
            id: staged.id, file: staged.url, filename: staged.filename, originalFilename: staged.originalFilename,
            prepared: staged.prepared)
        committed = result == .added
        return result
    }

    private func addTrack(
        id: String, file: URL, filename: String, originalFilename: String, prepared: PreparedFile,
        folderID: String? = nil
    ) async throws -> MusicImportResult {
        if track(matching: prepared.fingerprint) != nil { return .duplicate }
        let contents: FileContents
        if let read = prepared.contents {
            contents = read
        } else {
            // The song it matched has been removed since.
            contents = try await Self.contents(of: file)
        }
        let metadata = contents.metadata
        await deletingArtwork?.value
        let entry = LocalTrack(
            id: id, filename: filename, title: metadata.title ?? Self.title(fromFilename: originalFilename),
            artist: metadata.artist, album: metadata.album, albumArtist: metadata.albumArtist,
            duration: Self.seconds(metadata.duration), track: metadata.track, disc: metadata.disc,
            artworkFilename: try await Self.saveArtwork(contents.artwork, for: id), lyrics: metadata.lyrics,
            metadata: metadata, originalFilename: originalFilename, metadataVersion: LocalMetadataReader.version,
            fingerprint: prepared.fingerprint, folderID: folderID
        )
        var table = lookup
        // Held only here, so it's changed in place too.
        savedLookup = nil
        index.append(entry)
        table.appended(in: index)
        savedLookup = table
        save(.batched)
        return .added
    }

    /// The contents of every song in the library, to recognise copies before reading their tags.
    private var knownContents: Set<String> { Set(index.tracks.compactMap { $0.fingerprint?.sha256 }) }

    private nonisolated static func prepare(_ file: URL, known: Set<String>) async throws -> PreparedFile {
        let fingerprint = try await fingerprint(file)
        let isKnown = known.contains(fingerprint.sha256)
        return PreparedFile(
            fingerprint: fingerprint,
            contents: isKnown ? nil : try await contents(of: file))
    }

    private nonisolated static func contents(of file: URL) async throws -> FileContents {
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable), !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
            throw LocalLibraryError.unsupported
        }
        return FileContents(
            metadata: try await LocalMetadataReader.read(file, asset: asset),
            artwork: await embeddedArtwork(in: file, asset: asset))
    }

    /// Saves a song's cover and returns its file's name; nil without a cover.
    private nonisolated static func saveArtwork(_ data: Data?, for id: String) async throws -> String? {
        guard let data else { return nil }
        let name = id + ".artwork"
        try data.write(to: LibraryLocations.artwork.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// Works on a few files at once, since each spends much of its time waiting for the disk, and
    /// hands over the results one by one in the files' order.
    private static func inOrder<Item: Sendable, Output: Sendable>(
        _ items: [Item], work: @escaping @Sendable (Item) async throws -> Output,
        each: (Int, Result<Output, Error>) async -> Void
    ) async {
        await withTaskGroup(of: (Int, Result<Output, Error>).self) { group in
            var finished: [Int: Result<Output, Error>] = [:]
            var started = 0
            for position in items.indices {
                while started < items.count, started < position + 4 {
                    let index = started, item = items[started]
                    group.addTask {
                        do { return (index, .success(try await work(item))) } catch { return (index, .failure(error)) }
                    }
                    started += 1
                }
                while finished[position] == nil, let (index, result) = await group.next() { finished[index] = result }
                if let result = finished.removeValue(forKey: position) { await each(position, result) }
            }
        }
    }

    private func track(matching fingerprint: FileFingerprint) -> LocalTrack? {
        lookup.track(matching: fingerprint, in: index)
    }

    func filesForRefresh() async throws -> MusicFolderScan {
        let directory = root
        return try await Task.detached(priority: .userInitiated) { try MusicFolderScan.scan(directory) }.value
    }

    /// Runs work that may wait on a file provider, such as for iCloud Drive to download a song. Swift's own
    /// threads are few and shared by the whole app, so a slow download there would hold up covers and more.
    private nonisolated static func waiting<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            providerQueue.async { continuation.resume(returning: work()) }
        }
    }
    private nonisolated static let providerQueue = DispatchQueue(
        label: "app.harmony.files", qos: .userInitiated, attributes: .concurrent)

    /// Runs `body` off the main thread with coordinated read access, so a file provider such as
    /// iCloud Drive can download or settle the item first.
    private nonisolated static func coordinatedRead<Value: Sendable>(
        _ url: URL, _ body: @escaping @Sendable (URL) throws -> Value
    ) async throws -> Value {
        try await waiting { () -> Result<Value, Error> in
            var coordinationError: NSError?
            var result: Result<Value, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                result = Result { try body(url) }
            }
            if let coordinationError { return .failure(coordinationError) }
            return result ?? .failure(CocoaError(.fileReadUnknown))
        }.get()
    }

    func unindexedFiles(_ files: [URL]) async -> [URL] {
        let tracks = index.tracks(inFolder: nil), root = root
        return await Task.detached(priority: .userInitiated) {
            let indexed = Set(tracks.map(\.filename))
            return files.filter { url in
                MusicFolderScan.relativePath(of: url, in: root).map { !indexed.contains($0) } ?? false
            }
        }.value
    }

    /// Drops songs whose files were deleted from Harmony's folder (for example in the Files app).
    func removeMissingFiles() async throws -> [LocalTrack] {
        // Never treat an unreadable folder as an empty one.
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        // Linked folders are checked by their own scans.
        let tracks = index.tracks(inFolder: nil), root = root
        let missing = await Task.detached(priority: .userInitiated) {
            tracks.filter { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0.filename).path) }
        }.value
        // Songs removed while the files were checked are already gone.
        let current = missing.filter { track($0.id) != nil }
        guard !current.isEmpty else { return [] }
        var updated = index
        updated.remove(Set(current.map(\.id)))
        save(updated)
        deleteArtwork(of: current)
        return current
    }

    /// Hashes files that are new to the library's records or have changed since.
    func refreshFingerprints(progress: ((Int, Int) -> Void)? = nil) async throws -> [String] {
        let total = index.tracks.count
        let tracks = index.tracks, root = root, folders = folderURLs
        progress?(0, total)
        let due = await Task.detached(priority: .userInitiated) {
            tracks.compactMap { track -> (track: LocalTrack, url: URL)? in
                guard let url = Self.url(for: track, root: root, folders: folders),
                    track.fingerprint?.isCurrent(at: url) != true
                else { return nil }
                // Missing linked files are left to the folder's next scan.
                guard track.folderID == nil || FileManager.default.fileExists(atPath: url.path) else { return nil }
                return (track, url)
            }
        }.value
        progress?(total - due.count, total)
        var failures: [String] = []
        var changes: [String: FileFingerprint?] = [:]
        await Self.inOrder(due) {
            try await Self.fingerprint($0.url, cached: $0.track.fingerprint)
        } each: { position, result in
            let track = due[position].track
            var fingerprint: FileFingerprint?
            do { fingerprint = try result.get() } catch {
                failures.append("\(track.originalFilename ?? track.filename): \(error.localizedDescription)")
            }
            if fingerprint != track.fingerprint { changes.updateValue(fingerprint, forKey: track.id) }
            progress?(total - due.count + position + 1, total)
        }
        if !changes.isEmpty {
            var updated = index
            updated.setFingerprints(changes)
            save(updated)
        }
        return failures
    }

    private nonisolated static func fingerprint(_ url: URL, cached: FileFingerprint? = nil) async throws
        -> FileFingerprint
    {
        try await coordinatedRead(url) { try FileFingerprint.read($0, cached: cached) }
    }

    /// Files the system hands Harmony as private copies: the picker's and "Open in" inboxes.
    private nonisolated static func isAppOwnedTemporary(_ url: URL) -> Bool {
        var roots = [FileManager.default.temporaryDirectory]
        if let documents = try? FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        {
            roots.append(documents.appendingPathComponent("Inbox", isDirectory: true))
        }
        return roots.contains { MusicFolderScan.relativePath(of: url, in: $0) != nil }
    }

    private nonisolated static func seconds(_ duration: Double?) -> Int? {
        duration.flatMap { $0.isFinite ? Int(max(0, $0)) : nil }
    }

    private nonisolated static func title(fromFilename name: String) -> String {
        URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    }

    private nonisolated static func embeddedArtwork(in url: URL, asset: AVURLAsset) async -> Data? {
        if url.pathExtension.lowercased() == "flac", let data = try? FLACArtwork.image(in: url),
            UIImage(data: data) != nil
        {
            return data
        }
        var metadata = (try? await asset.load(.commonMetadata)) ?? []
        metadata += (try? await asset.load(.metadata)) ?? []
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            metadata += (try? await asset.loadMetadata(for: format)) ?? []
        }
        for item in metadata {
            guard
                item.commonKey == .commonKeyArtwork || item.identifier == .commonIdentifierArtwork
                    || item.identifier == .iTunesMetadataCoverArt || item.identifier == .id3MetadataAttachedPicture
            else { continue }
            if let data = try? await item.load(.dataValue), UIImage(data: data) != nil { return data }
        }
        return nil
    }

    /// Re-reads tags when forced or when the reader version changes, and restores artwork whose saved
    /// copy has gone missing. Other files are not reopened, so launch-time checks stay cheap.
    /// One unreadable file is reported and skipped; the index is written once at the end.
    func refreshImportedMetadata(force: Bool = false) async -> MetadataRefreshResult {
        var result = MetadataRefreshResult()
        // Checking thousands of files at launch would stall scrolling, so it's done off the main thread.
        let tracks = index.tracks, root = root, folders = folderURLs
        let due = await Task.detached(priority: .utility) {
            tracks.compactMap { track -> MetadataCheck? in
                let needsMetadata = force || track.metadataVersion != LocalMetadataReader.version
                guard needsMetadata || track.artworkFilename != nil,
                    let url = Self.url(for: track, root: root, folders: folders)
                else { return nil }
                return MetadataCheck(
                    track: track, url: url, needsMetadata: needsMetadata,
                    artwork: track.artworkFilename.map(self.artworkFile)
                ).checked()
            }
        }.value
        var refreshed: [LocalTrack] = []
        await Self.inOrder(due) {
            try await Self.reread($0)
        } each: { position, track in
            let old = due[position].track
            do { refreshed.append(try track.get()) } catch {
                result.failures.append("\(old.originalFilename ?? old.filename): \(error.localizedDescription)")
            }
        }
        if !refreshed.isEmpty {
            result.changed = true
            artworkKeys = [:]
            var updated = index
            updated.replace(refreshed)
            save(updated)
        }
        return result
    }

    private nonisolated static func reread(_ check: MetadataCheck) async throws -> LocalTrack {
        let track = check.track, song = track.song, asset = AVURLAsset(url: check.url)
        // Missing artwork that can't be recovered is cleared so it isn't retried on every launch.
        let artwork =
            try await saveArtwork(await embeddedArtwork(in: check.url, asset: asset), for: track.id)
            ?? (check.artworkMissing ? nil : track.artworkFilename)
        guard check.needsMetadata else {
            return LocalTrack(
                id: track.id, filename: track.filename, title: song.title, artist: song.artist,
                album: song.album, albumArtist: song.albumArtist, duration: song.duration,
                track: song.track, disc: song.discNumber, artworkFilename: artwork,
                lyrics: track.lyrics, added: track.added, metadata: track.metadata,
                originalFilename: track.originalFilename, metadataVersion: track.metadataVersion,
                fingerprint: track.fingerprint, edits: track.edits, folderID: track.folderID)
        }
        // Tags read from the file are authoritative, so removed tags are cleared too.
        let metadata = try await LocalMetadataReader.read(check.url, asset: asset)
        let fallbackTitle = track.originalFilename.map(title(fromFilename:)) ?? song.title
        return LocalTrack(
            id: track.id, filename: track.filename, title: metadata.title ?? fallbackTitle,
            artist: metadata.artist, album: metadata.album, albumArtist: metadata.albumArtist,
            duration: seconds(metadata.duration) ?? song.duration,
            track: metadata.track, disc: metadata.disc, artworkFilename: artwork,
            lyrics: metadata.lyrics, added: track.added, metadata: metadata,
            originalFilename: track.originalFilename, metadataVersion: LocalMetadataReader.version,
            fingerprint: track.fingerprint, edits: track.edits, folderID: track.folderID)
    }

    /// Saves edited tag values in the index; the audio file isn't changed.
    func edit(_ id: String, fields: TrackFields) throws {
        guard let track = track(id) else { throw LocalLibraryError.missing }
        var updated = index
        updated.replace([track.editing(fields)])
        save(updated)
    }

    /// Deletes an imported copy. A linked song is only hidden: its file stays in the folder.
    func remove(_ id: String) throws {
        guard let track = track(id) else { return }
        if track.folderID != nil {
            index.hide(id)
        } else {
            // A file that can't be deleted keeps its song.
            let file = root.appendingPathComponent(track.filename)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            index.remove(id)
        }
        save(.now)
        deleteArtwork(of: [track])
    }
    /// Where a song's file should be. Asking about a linked one can wait on iCloud, so it's passed to
    /// other threads to look for.
    private struct SongFile: Sendable {
        let url: URL
        let title: String
        /// Its linked folder's name; nil for Harmony's own copies.
        let folder: String?

        /// Checks that the file is there, and asks iCloud for one that isn't on the device. Current files
        /// are left alone, and reading a dataless file downloads it on demand.
        func find() throws -> URL {
            let exists = { FileManager.default.fileExists(atPath: $0) }
            guard let folder else {
                guard exists(url.path) else { throw LocalLibraryError.missing }
                return url
            }
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus
            if let status, status != .current { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
            guard !exists(url.path) else { return url }
            let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
            throw exists(placeholder.path)
                ? LocalLibraryError.downloading(title) : LocalLibraryError.missingFromFolder(folder)
        }

        /// Whether it's on the device. iCloud songs may still need downloading; reading one before then
        /// makes the reader wait for the whole download.
        var isOnDevice: Bool {
            var url = url
            url.removeAllCachedResourceValues()
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus
            return status != .notDownloaded && FileManager.default.fileExists(atPath: url.path)
        }
    }
    private func file(of id: String) throws -> SongFile {
        guard let track = track(id) else { throw LocalLibraryError.missing }
        let folder = track.folderID.map { index.folder($0)?.name ?? "Linked folder" }
        guard let url = url(for: track) else { throw LocalLibraryError.folderUnavailable(folder ?? "Harmony") }
        return SongFile(url: url, title: track.song.title, folder: folder)
    }

    /// The song's file if it can be read right away; nil when it's missing or still in iCloud.
    func readyURL(_ id: String) -> URL? {
        guard let file = try? file(of: id), let url = try? file.find(), file.isOnDevice, !isSimulatingDownload(of: url)
        else { return nil }
        return url
    }

    /// As `readyURL`, but looks off the main thread and never asks iCloud for the song.
    func localURL(_ id: String) async -> URL? {
        guard let file = try? file(of: id) else { return nil }
        return await Self.waiting { file.isOnDevice } ? file.url : nil
    }

    private func isSimulatingDownload(of url: URL) -> Bool {
        #if DEBUG
            guard let delay = Self.simulatedDownloadDelay else { return false }
            let asked = simulatedDownloads[url] ?? Date()
            simulatedDownloads[url] = asked
            return Date().timeIntervalSince(asked) < delay
        #else
            return false
        #endif
    }

    #if DEBUG
        /// Simulators have no iCloud Drive, so `-HarmonyDownloadDelay <seconds>` makes linked
        /// songs act as if they take that long to download, from when they're first asked for.
        private static let simulatedDownloadDelay: TimeInterval? = {
            let value = UserDefaults.standard.double(forKey: "HarmonyDownloadDelay")
            return value > 0 ? value : nil
        }()
        private var simulatedDownloads: [URL: Date] = [:]
    #endif

    /// The song's file once it's on the device. A song iCloud hasn't downloaded is asked for and
    /// waited on without blocking, for up to `timeout`.
    func downloadedURL(
        _ id: String, timeout: Duration = .seconds(20), checkingEvery interval: Duration = .milliseconds(500)
    ) async throws -> URL {
        let deadline = ContinuousClock.now + timeout
        while true {
            let file = try file(of: id)
            let found = await Self.waiting { Result { (url: try file.find(), ready: file.isOnDevice) } }
            do {
                let (url, ready) = try found.get()
                if ready, !isSimulatingDownload(of: url) { return url }
            } catch LocalLibraryError.downloading {}
            guard ContinuousClock.now < deadline else {
                throw LocalLibraryError.notDownloaded(file.title)
            }
            try await Task.sleep(for: interval)
        }
    }

    /// Asks iCloud for songs that will play soon, without waiting for them.
    func requestDownloads(_ ids: [String]) async {
        let files = ids.compactMap { try? file(of: $0) }.filter { $0.folder != nil }
        guard !files.isEmpty else { return }
        await Self.waiting { for file in files { _ = try? file.find() } }
    }

    /// Asks iCloud for a linked folder's songs that aren't on the device, such as ones iOS removed
    /// to free up space, while leaving 2 GB free. Returns the IDs of those still to download.
    /// `songs` limits the check to those, such as the ones an earlier check found missing.
    func downloadMissing(inFolder id: String, only songs: Set<String>? = nil) async -> Set<String> {
        guard let directory = folderURLs[id] else { return [] }
        let index = index
        #if DEBUG
            if Self.simulatedDownloadDelay != nil {
                let files = index.tracks(inFolder: id).filter { songs?.contains($0.id) ?? true }
                return Set(
                    files.filter { isSimulatingDownload(of: directory.appendingPathComponent($0.filename)) }.map(\.id))
            }
        #endif
        return await Task.detached(priority: .utility) {
            var missing: Set<String> = []
            var free =
                (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            for file in index.tracks where file.folderID == id && songs?.contains(file.id) != false {
                let url = directory.appendingPathComponent(file.filename)
                let values = try? url.resourceValues(forKeys: [
                    .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .fileSizeKey,
                ])
                guard values?.ubiquitousItemDownloadingStatus == .notDownloaded else { continue }
                missing.insert(file.id)
                let size = Int64(values?.fileSize ?? 0)
                guard values?.ubiquitousItemIsDownloading != true, free - size > 2_000_000_000 else { continue }
                if (try? FileManager.default.startDownloadingUbiquitousItem(at: url)) != nil { free -= size }
            }
            return missing
        }.value
    }

    /// Where the song's saved cover is, or nil when it has none.
    func artworkURL(_ id: String) -> URL? {
        track(id)?.artworkFilename.map(artworkFile)
    }
    /// Identifies a song's cover by its image data. Songs from one album each save their own copy
    /// of the cover, so their IDs differ while the picture is the same.
    func cachedArtworkKey(_ id: String) -> String? { artworkKeys[id] }
    /// Hashes the cover off the main thread; nil when the song has no cover.
    func loadArtworkKey(_ id: String) async -> String? {
        if let key = artworkKeys[id] { return key }
        guard let filename = track(id)?.artworkFilename else { return nil }
        let url = artworkFile(filename)
        let key = await Task.detached(priority: .utility) {
            (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        }.value
        if let key { artworkKeys[id] = key }
        return key
    }
    func lyrics(for song: Song) -> [StructuredLyrics] {
        guard let track = track(song.id) else { return [] }
        var texts: [String] = []
        for key in ["SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS", "UNSYNCHRONIZEDLYRICS"] {
            for text in track.metadata?.values(key) ?? [] where !texts.contains(text) { texts.append(text) }
        }
        if texts.isEmpty, let text = track.lyrics, !text.isEmpty { texts = [text] }
        return texts.map { EmbeddedLyrics.parse($0) }.filter(\.hasContent)
    }
}

enum LocalLibraryError: LocalizedError {
    case missing, unsupported, folderUnavailable(String), downloading(String), ownFolder
    case missingFromFolder(String), notDownloaded(String)
    var errorDescription: String? {
        switch self {
        case .missing: "This file is no longer in Harmony. Import it again from Files."
        case .unsupported: "Not an audio file this device can play."
        case .folderUnavailable(let name):
            "Harmony can’t open “\(name)”. Reconnect it in Browse."
        case .downloading(let title): "“\(title)” is downloading from iCloud. Try again in a moment."
        case .missingFromFolder(let name):
            "This song is no longer in “\(name)”. It was moved or deleted in Files; rescan the folder in Browse."
        case .notDownloaded(let title):
            "“\(title)” couldn’t be downloaded from iCloud. Check your connection and try again."
        case .ownFolder: "That’s Harmony’s own music folder. Choose a folder elsewhere, such as in iCloud Drive."
        }
    }
}
