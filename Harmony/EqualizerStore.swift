import AVFoundation
import HarmonyCore
import Observation
import SwiftUI
import os

/// The equalizer's bands, and the presets the user has made or imported.
@MainActor
@Observable
final class EqualizerStore {
    private struct Saved: Codable {
        var isOn = false
        var bands = EqualizerPreset.flat.bands
        var presets: [EqualizerPreset] = []
        var custom: [EqualizerBand]?
    }

    private static let key = "equalizer"
    // Apart, so a page showing one of them isn't redrawn as another changes.
    var isOn: Bool { didSet { if isOn != oldValue { changed() } } }
    private(set) var layout: EqualizerLayout { didSet { if layout.bands != oldValue.bands { changed() } } }
    private(set) var presets: [EqualizerPreset] { didSet { if presets != oldValue { changed() } } }
    /// The preset the bands still match, or nil once they've been changed.
    private(set) var preset: EqualizerPreset?
    /// Whether the bands are worth keeping as a preset.
    private(set) var canSave = false
    /// Bands that were never saved, kept so that trying a preset doesn't lose them.
    private(set) var custom: [EqualizerBand]?
    @ObservationIgnored let unit = EqualizerUnit()
    @ObservationIgnored private var saving: Task<Void, Never>?

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        isOn = saved.isOn
        layout = EqualizerLayout(saved.bands)
        presets = saved.presets
        custom = saved.custom
        match()
        apply()
    }

    var bands: [EqualizerBand] { layout.bands }

    func select(_ id: Int) { if id != layout.selection { layout.select(id) } }
    func addBand() { layout.add() }
    func removeBand(_ id: Int) { layout.remove(id) }
    /// Does nothing once the band is gone: controls can outlast it by a moment.
    func change(_ id: Int, _ edit: (inout EqualizerBand) -> Void) {
        var changed = layout
        changed.change(id, edit)
        if changed != layout { layout = changed }
    }

    /// Plays with a preset, turning the equalizer on.
    func use(_ preset: EqualizerPreset) { use(preset.bands) }
    func useCustom() { if let custom, !canSave { use(custom) } else { isOn = true } }

    private func use(_ bands: [EqualizerBand]) {
        if canSave { custom = self.bands }
        layout.replace(with: bands)
        isOn = true
    }

    /// Keeps the bands under `name`, in place of a preset already called that.
    func add(_ preset: EqualizerPreset) {
        if let index = presets.firstIndex(where: { $0.name == preset.name }) {
            presets[index] = preset
        } else {
            presets = (presets + [preset]).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    func remove(_ removed: [EqualizerPreset]) { presets.removeAll { removed.contains($0) } }

    private func match() {
        let bands = bands, match = (presets + EqualizerPreset.builtIn).first { $0.bands == bands }
        if match != preset { preset = match }
        if canSave != (match == nil && !bands.isEmpty) { canSave.toggle() }
        // Saved by now.
        if custom != nil, custom == match?.bands { custom = nil }
    }

    private func changed() {
        match()
        apply()
        save()
    }

    private func apply() { unit.set(isOn ? bands : []) }

    /// Waits for a pause, since dragging a band changes it many times a second.
    private func save() {
        saving?.cancel()
        saving = Task {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            let saved = Saved(isOn: isOn, bands: bands, presets: presets, custom: custom)
            UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.key)
        }
    }
}

/// Hands the bands to the audio thread, which filters what's about to be heard. A change is heard at once: it
/// doesn't wait for the audio already read.
final class EqualizerUnit: @unchecked Sendable {
    private struct State {
        var bands: [EqualizerBand] = []
        var rate = 48_000.0
        /// Counts the changes, so a setting worked out for an older one is left out.
        var version = 0
        var setting = EqualizerFilter.Setting.off
        /// Whether the audio thread has yet to pick up `setting`.
        var changed = false
        /// Whether the audio before it has nothing to do with the audio after, as with a new sample rate.
        var fresh = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Only touched while audio plays, on its thread.
    private let filter = EqualizerFilter()

    /// No bands leave the sound untouched.
    func set(_ bands: [EqualizerBand]) { update { $0.bands = bands } }

    func prepare(rate: Double) {
        update {
            $0.rate = rate
            $0.fresh = true
        }
    }

    /// Works out the filters without holding the lock, so the audio thread can always get at them.
    private func update(_ change: @Sendable (inout State) -> Void) {
        let (bands, rate, version) = state.withLock {
            change(&$0)
            $0.version += 1
            return ($0.bands, $0.rate, $0.version)
        }
        let setting = bands.isEmpty ? .off : EqualizerFilter.Setting(bands, rate: rate)
        state.withLock {
            guard $0.version == version else { return }
            $0.setting = setting
            $0.changed = true
        }
    }

    /// Filters audio in place, on the audio thread, which never waits: a setting that's just being changed is
    /// picked up a moment later.
    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        state.withLockIfAvailableUnchecked { state in
            guard state.changed else { return }
            filter.apply(state.setting, gliding: !state.fresh)
            state.changed = false
            state.fresh = false
        }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let left = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        filter.process(
            left, buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil, frames: frames)
    }
}

/// Finds corrections for headphones in AutoEq's collection. Nothing is asked for until the user looks for them.
enum HeadphoneCorrections {
    @concurrent static func all() async throws -> [MeasuredHeadphones] {
        let found = MeasuredHeadphones.all(in: try await text(at: MeasuredHeadphones.list))
        guard !found.isEmpty else { throw URLError(.cannotParseResponse) }
        return found
    }

    @concurrent static func matching(_ query: String, in all: [MeasuredHeadphones]) async -> [MeasuredHeadphones] {
        MeasuredHeadphones.matching(query, in: all)
    }

    @concurrent static func preset(for headphones: MeasuredHeadphones) async throws -> EqualizerPreset {
        guard let address = headphones.correction else { throw URLError(.badURL) }
        return EqualizerPreset(name: headphones.name, bands: try EqualizerFile.bands(from: try await text(at: address)))
    }

    /// Reads a file the user picked.
    @concurrent static func preset(from file: URL) async throws -> EqualizerPreset {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        // Settings are a few hundred bytes; anything big is another kind of file.
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 100_000 else {
            throw EqualizerFile.Problem.noBands
        }
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        let name = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "")
        return EqualizerPreset(name: name, bands: try EqualizerFile.bands(from: text))
    }

    static func message(for error: Error) -> String {
        switch error {
        case EqualizerFile.Problem.noBands:
            "This file has no parametric equalizer settings. AutoEq’s end in “ParametricEQ.txt”."
        case EqualizerFile.Problem.tooManyBands(let count):
            "This file has \(count) bands. Harmony can use up to \(Equalizer.maximumBands)."
        default: error.localizedDescription
        }
    }

    private static func text(at address: URL) async throws -> String {
        var request = URLRequest(url: address)
        request.timeoutInterval = 20
        request.setValue("Harmony/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }
}
