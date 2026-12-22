import AppIntents

/// What the widgets' buttons do. iOS runs these in the app, in the background, so music starts
/// without opening it. HarmonyWidgets/PlaybackIntents.swift links to this file: both need the types,
/// but only the app sets `run`.
enum PlaybackCommand {
    case toggle, next, previous
    @MainActor static var run: ((PlaybackCommand) async -> Void)?
}

struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await PlaybackCommand.run?(.toggle)
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await PlaybackCommand.run?(.next)
        return .result()
    }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await PlaybackCommand.run?(.previous)
        return .result()
    }
}
