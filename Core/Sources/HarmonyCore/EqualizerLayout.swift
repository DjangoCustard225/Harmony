/// The equalizer's bands as they're being edited, and which one is picked. Each band keeps its own number for as
/// long as it exists, so a tap or a drag that arrives after its band is gone does nothing, instead of reaching the
/// band that took its place.
public struct EqualizerLayout: Equatable, Sendable {
    public struct Slot: Identifiable, Equatable, Sendable {
        public let id: Int
        public fileprivate(set) var band: EqualizerBand
    }

    public private(set) var slots: [Slot] = []
    /// The picked band, which always exists unless there are none.
    public private(set) var selection: Int?
    private var nextID = 0

    /// Bands past the most there can be are left out.
    public init(_ bands: [EqualizerBand] = []) {
        replace(with: bands)
        selection = slots.first?.id
    }

    public var bands: [EqualizerBand] { slots.map(\.band) }
    public var isFull: Bool { slots.count >= Equalizer.maximumBands }
    /// The last band stays, since an equalizer without any does nothing.
    public var canRemove: Bool { slots.count > 1 }
    public var selected: Slot? { slots.first { $0.id == selection } }
    /// The band's settings, or nil once it's gone.
    public subscript(id: Int) -> EqualizerBand? { slots.first { $0.id == id }?.band }

    public mutating func select(_ id: Int) { if self[id] != nil { selection = id } }

    public mutating func change(_ id: Int, _ edit: (inout EqualizerBand) -> Void) {
        if let index = slots.firstIndex(where: { $0.id == id }) { edit(&slots[index].band) }
    }

    /// Adds a band where there's most room, and picks it.
    public mutating func add() {
        guard !isFull else { return }
        append(Equalizer.newBand(among: bands))
        selection = slots.last?.id
    }

    /// If the band was picked, the next one is picked instead, or the last.
    public mutating func remove(_ id: Int) {
        guard canRemove, let index = slots.firstIndex(where: { $0.id == id }) else { return }
        slots.remove(at: index)
        if selection == id { selection = (index < slots.count ? slots[index] : slots.last)?.id }
    }

    /// Takes on other bands. Those in the same places keep their numbers, so they can glide to the new settings.
    public mutating func replace(with bands: [EqualizerBand]) {
        let bands = bands.prefix(Equalizer.maximumBands)
        slots.removeLast(max(0, slots.count - bands.count))
        for (index, band) in bands.enumerated() {
            if index < slots.count { slots[index].band = band } else { append(band) }
        }
        if selected == nil { selection = slots.last?.id }
    }

    private mutating func append(_ band: EqualizerBand) {
        slots.append(Slot(id: nextID, band: band))
        nextID += 1
    }
}
