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
    }

    private static let key = "equalizer"
    private var saved: Saved {
        didSet {
            if saved.isOn != oldValue.isOn || saved.bands != oldValue.bands { apply() }
            save()
        }
    }
    @ObservationIgnored let unit = EqualizerUnit()
    @ObservationIgnored private var saving: Task<Void, Never>?

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        var saved = data.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        saved.bands = Array(saved.bands.prefix(Equalizer.maximumBands))
        self.saved = saved
        apply()
    }

    var isOn: Bool {
        get { saved.isOn }
        set { saved.isOn = newValue }
    }
    var bands: [EqualizerBand] {
        get { saved.bands }
        set { saved.bands = newValue }
    }
    var presets: [EqualizerPreset] { saved.presets }
    /// The preset the bands still match, or nil once they've been changed.
    var preset: EqualizerPreset? { (presets + EqualizerPreset.builtIn).first { $0.bands == bands } }

    /// Plays with a preset, turning the equalizer on.
    func use(_ preset: EqualizerPreset) {
        saved.bands = preset.bands
        saved.isOn = true
    }

    /// Keeps the bands under `name`, in place of a preset already called that.
    func add(_ preset: EqualizerPreset) {
        if let index = presets.firstIndex(where: { $0.name == preset.name }) {
            saved.presets[index] = preset
        } else {
            saved.presets.append(preset)
            saved.presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func removePresets(at offsets: IndexSet) { saved.presets.remove(atOffsets: offsets) }

    private func apply() { unit.set(saved.isOn ? saved.bands : []) }

    /// Waits for a pause, since dragging a band changes it many times a second.
    private func save() {
        saving?.cancel()
        saving = Task {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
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

    private func update(_ change: @Sendable (inout State) -> Void) {
        state.withLock {
            change(&$0)
            $0.setting = $0.bands.isEmpty ? .off : EqualizerFilter.Setting($0.bands, rate: $0.rate)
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
