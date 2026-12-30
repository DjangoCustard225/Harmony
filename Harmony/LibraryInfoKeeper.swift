import Foundation
import HarmonyCore
import Network
import UIKit

/// Looks up the library's artists and albums before their pages are opened, and clears what's saved about those
/// that are gone. It does so in short bursts while Harmony is open on Wi-Fi, so the radio can rest in between, and
/// only once for each. Anything someone is waiting for goes first.
@MainActor
final class LibraryInfoKeeper {
    /// The library, or nil while it's being read or changed.
    var contents: () -> (songs: [Song], newestAlbums: [Album])? = { nil }

    private let profiles: ArtistProfileStore
    private let covers: MotionArtworkStore
    private var isActive = false
    private var work: Task<Void, Never>?
    /// Set while `work` still has something to do.
    private var isWorking = false
    /// When what's saved was last compared with the library as it is now.
    private var tidied: Date?
    private var monitor: NWPathMonitor?
    private var isOnWiFi = false
    /// Couldn't be looked up, which isn't tried again until the next launch.
    private var failed: Set<String> = []
    private var restUntil = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    /// A burst stays under half of the searches Apple allows in a minute, which leaves room for opened pages.
    private static let burst = 6
    private static let rest: Duration = .seconds(60)
    private static let perDay = 200
    private static let dayKey = "infoAheadDay", usedKey = "infoAheadUsed"

    init(profiles: ArtistProfileStore, covers: MotionArtworkStore) {
        self.profiles = profiles
        self.covers = covers
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification]
        {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.resumeIfIdle() }
                })
        }
    }

    // MARK: Starting and stopping

    /// Harmony is on screen and has caught up with its folders.
    func start() {
        guard !isActive, UIApplication.shared.applicationState != .background else { return }
        isActive = true
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnWiFi = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor in
                guard let self, self.isOnWiFi != isOnWiFi else { return }
                self.isOnWiFi = isOnWiFi
                self.resumeIfIdle()
            }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
        restart()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        monitor?.cancel()
        monitor = nil
        isOnWiFi = false
        work?.cancel()
        isWorking = false
        save()
    }

    func libraryDidChange() {
        tidied = nil
        restart()
    }

    /// Something that held the work up may have changed.
    func resumeIfIdle() { if !isWorking { restart() } }

    private func restart() {
        work?.cancel()
        isWorking = false
        guard isActive else { return }
        isWorking = true
        work = Task {
            await run()
            if !Task.isCancelled { isWorking = false }
        }
    }

    // MARK: Working

    private func run() async {
        // Opening the app comes first, and changes often come several at a time.
        guard await pause(.seconds(8)), let contents = contents() else { return }
        let needsTidying = tidied.map { Date().timeIntervalSince($0) > 86400 } ?? true
        guard needsTidying || canLookUp else { return }
        let info = await Self.info(contents.songs, contents.newestAlbums)
        guard !Task.isCancelled else { return }
        if needsTidying {
            await profiles.tidy(keeping: info.artistKeys)
            await covers.tidy(keeping: info.albumKeys)
            guard !Task.isCancelled else { return }
            tidied = Date()
        }
        await lookUp(info.items)
    }

    @concurrent private static func info(_ songs: [Song], _ albums: [Album]) async -> LibraryInfo {
        LibraryInfo(songs: songs, newestAlbums: albums)
    }

    private var canLookUp: Bool {
        let device = ProcessInfo.processInfo
        return isActive && isOnWiFi && ArtistProfileStore.isEnabled && Date() > restUntil
            && !device.isLowPowerModeEnabled && [.nominal, .fair].contains(device.thermalState)
    }

    private func lookUp(_ items: [LibraryInfo.Item]) async {
        defer { save() }
        var done = 0, failures = 0
        let defaults = UserDefaults.standard
        for item in items where !isKnown(item) {
            guard canLookUp, contents() != nil else { return }
            while profiles.isBusy || covers.isBusy {
                guard await pause(.seconds(2)) else { return }
            }
            var allowance = DailyAllowance(
                limit: Self.perDay, day: defaults.integer(forKey: Self.dayKey),
                used: defaults.integer(forKey: Self.usedKey))
            guard allowance.take() else { return }
            defaults.set(allowance.day, forKey: Self.dayKey)
            defaults.set(allowance.used, forKey: Self.usedKey)
            let succeeded = await ArtistProfileClient.$isAhead.withValue(true) { await lookUp(item) }
            guard !Task.isCancelled else { return }
            failures = succeeded ? 0 : failures + 1
            if !succeeded { failed.insert(key(item)) }
            // Apple may be turning requests away, or the Wi-Fi leads nowhere.
            guard failures < 3 else {
                restUntil = Date().addingTimeInterval(15 * 60)
                return
            }
            done += 1
            if done.isMultiple(of: Self.burst) { save() }
            guard await pause(done.isMultiple(of: Self.burst) ? Self.rest : .milliseconds(300)) else { return }
        }
    }

    private func lookUp(_ item: LibraryInfo.Item) async -> Bool {
        switch item {
        case .artist(let name): await profiles.lookUpAhead(name)
        case .album(let album): await covers.lookUpAhead(album)
        }
    }

    private func isKnown(_ item: LibraryInfo.Item) -> Bool {
        guard !failed.contains(key(item)) else { return true }
        return switch item {
        case .artist(let name): profiles.isKnown(name)
        case .album(let album): covers.isKnown(album)
        }
    }

    private func key(_ item: LibraryInfo.Item) -> String {
        switch item {
        case .artist(let name): name
        case .album(let album): album.key
        }
    }

    /// What's found ahead of time is written once per burst, since each write holds everything.
    private func save() {
        profiles.save()
        covers.save()
    }

    /// False if the work was cancelled meanwhile.
    private func pause(_ duration: Duration) async -> Bool {
        (try? await Task.sleep(for: duration, tolerance: duration / 10)) != nil
    }
}
