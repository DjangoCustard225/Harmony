import Combine
import HarmonyCore
import MediaPlayer

/// Owns lock-screen command registrations for the lifetime of the player.
@MainActor
final class RemotePlaybackCommands {
    private var targets: [(MPRemoteCommand, Any)] = []
    private var queueChanges: AnyCancellable?

    init(player: PlayerStore) {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, player: player) { $0.resume() }
        bind(center.pauseCommand, player: player) { $0.pause() }
        bind(center.togglePlayPauseCommand, player: player) { $0.toggle() }
        bind(center.nextTrackCommand, player: player) { $0.next() }
        bind(center.previousTrackCommand, player: player) { $0.previous() }
        let target = center.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in player?.seek(position) }
            return .success
        }
        targets.append((center.changePlaybackPositionCommand, target))
        // "Hey Siri, turn on shuffle."
        let shuffle = center.changeShuffleModeCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let shuffled = event.shuffleType != .off
            Task { @MainActor in player?.setShuffled(shuffled) }
            return .success
        }
        targets.append((center.changeShuffleModeCommand, shuffle))
        let repeating = center.changeRepeatModeCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode =
                switch event.repeatType {
                case .one: .one
                case .all: .all
                default: .off
                }
            Task { @MainActor in player?.setRepeat(mode) }
            return .success
        }
        targets.append((center.changeRepeatModeCommand, repeating))
        // Siri and the car's buttons show this, whichever screen changed it.
        queueChanges = player.$queue.sink { queue in
            center.changeShuffleModeCommand.currentShuffleType = queue.shuffled ? .items : .off
            center.changeRepeatModeCommand.currentRepeatType =
                switch queue.repeatMode {
                case .off: .off
                case .one: .one
                case .all: .all
                }
        }
    }

    private func bind(_ command: MPRemoteCommand, player: PlayerStore, action: @escaping (PlayerStore) -> Void) {
        let target = command.addTarget { [weak player] _ in
            Task { @MainActor in if let player { action(player) } }
            return .success
        }
        targets.append((command, target))
    }

    deinit {
        targets.forEach { $0.0.removeTarget($0.1) }
    }
}
