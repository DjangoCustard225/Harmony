import CarPlay
import HarmonyCore

/// One row on the car's screen.
struct CarPlayRow {
    struct Cover {
        /// Says when the picture has changed.
        let key: String
        var round = false
        /// Reads the picture at no more than this many pixels a side.
        let load: @MainActor (Int) async -> UIImage?
    }

    var id: String
    let title: String
    var detail: String?
    /// Shown until the cover loads, or when there is none.
    let symbol: String
    var cover: Cover?
    /// Set on rows that play a song, to mark the one playing.
    var songID: String?
    var accessory = CPListItemAccessoryType.none
    /// The row shows a spinner until this returns.
    let action: @MainActor () async -> Void
}

struct CarPlaySection {
    var header: String?
    /// One character for the letter strip beside the list.
    var letter: String?
    var rows: [CarPlayRow]
}

/// A list on the car's screen that follows the library. Changes update rows in place, since
/// replacing the list's rows scrolls it back to the top while someone is driving.
@MainActor
final class CarPlayPage {
    let template: CPListTemplate
    private let content: () -> [CarPlaySection]
    private var items: [String: CPListItem] = [:]
    private var rows: [String: CarPlayRow] = [:]
    private var layout: [Layout] = []
    /// The cover each row shows now, by row ID.
    private var covers: [String: String] = [:]
    private var loadingCovers: Task<Void, Never>?

    private struct Layout: Equatable {
        let header: String?
        let letter: String?
        let ids: [String]
    }

    init(title: String, empty: String = "No songs", content: @escaping () -> [CarPlaySection]) {
        template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [empty]
        self.content = content
    }

    deinit { loadingCovers?.cancel() }

    func refresh(playing: String?, images: CarPlayImages) {
        let sections = Self.fitted(content())
        var shown: [CarPlayRow] = []
        for row in sections.flatMap(\.rows) {
            update(row, playing: playing, images: images)
            shown.append(row)
        }
        let layout = sections.map { Layout(header: $0.header, letter: $0.letter, ids: $0.rows.map(\.id)) }
        if layout != self.layout {
            self.layout = layout
            template.updateSections(
                sections.map { section in
                    CPListSection(
                        items: section.rows.compactMap { items[$0.id] }, header: section.header,
                        sectionIndexTitle: section.letter)
                })
            let ids = Set(shown.map(\.id))
            items = items.filter { ids.contains($0.key) }
            rows = rows.filter { ids.contains($0.key) }
            covers = covers.filter { ids.contains($0.key) }
        }
        loadCovers(for: shown, images: images)
    }

    /// The sections cut to what the car shows, with a song listed twice given an ID for each row.
    private static func fitted(_ sections: [CarPlaySection]) -> [CarPlaySection] {
        var room = CPListTemplate.maximumItemCount
        var seen: [String: Int] = [:]
        return sections.filter { !$0.rows.isEmpty }.prefix(CPListTemplate.maximumSectionCount).compactMap { section in
            var section = section
            section.rows = section.rows.prefix(room).map { row in
                var row = row
                let copies = seen[row.id, default: 0]
                seen[row.id] = copies + 1
                if copies > 0 { row.id += "#\(copies)" }
                return row
            }
            room -= section.rows.count
            return section.rows.isEmpty ? nil : section
        }
    }

    private func update(_ row: CarPlayRow, playing: String?, images: CarPlayImages) {
        let item: CPListItem
        if let existing = items[row.id], let old = rows[row.id] {
            item = existing
            if old.title != row.title { item.setText(row.title) }
            if old.detail != row.detail { item.setDetailText(row.detail) }
            if old.accessory != row.accessory { item.accessoryType = row.accessory }
            if row.cover == nil, covers[row.id] != nil {
                covers[row.id] = nil
                item.setImage(images.placeholder(row.symbol))
            }
        } else {
            item = CPListItem(
                text: row.title, detailText: row.detail, image: images.placeholder(row.symbol), accessoryImage: nil,
                accessoryType: row.accessory)
            items[row.id] = item
        }
        rows[row.id] = row
        let isPlaying = row.songID != nil && row.songID == playing
        if item.isPlaying != isPlaying { item.isPlaying = isPlaying }
        // The row's songs may have changed, so it always gets the newest action.
        item.handler = { _, completion in
            Task { @MainActor in
                await row.action()
                completion()
            }
        }
    }

    /// Loads missing covers one at a time, from the top of the list.
    private func loadCovers(for rows: [CarPlayRow], images: CarPlayImages) {
        let missing = rows.filter { row in row.cover.map { $0.key != covers[row.id] } ?? false }
        loadingCovers?.cancel()
        guard !missing.isEmpty else { return }
        loadingCovers = Task { [weak self] in
            for row in missing {
                guard let cover = row.cover else { continue }
                let image = await images.image(cover)
                guard !Task.isCancelled, let self else { return }
                // A cover that can't be read keeps its symbol and isn't tried again.
                covers[row.id] = cover.key
                if let image { items[row.id]?.setImage(image) }
            }
        }
    }
}

/// Square pictures at the size the car draws them.
@MainActor
final class CarPlayImages {
    private let scale: CGFloat
    /// Pixels a side. Kept small: long lists hold hundreds of covers in memory.
    private let pixels: Int
    private var placeholders: [String: UIImage] = [:]
    /// Covers still on a list somewhere, so songs and albums sharing one share its memory.
    private let shared = NSMapTable<NSString, UIImage>.strongToWeakObjects()

    init(traits: UITraitCollection) {
        // Exactly the size CarPlay asks for: it redraws anything larger at several times the memory.
        scale = max(traits.displayScale, 3)
        let size = CPListItem.maximumImageSize
        pixels = min(180, max(80, Int(max(size.width, size.height) * scale)))
    }

    func image(_ cover: CarPlayRow.Cover) async -> UIImage? {
        if let image = shared.object(forKey: cover.key as NSString) { return image }
        guard let source = await cover.load(pixels), source.size.width > 0, source.size.height > 0 else { return nil }
        let image = draw { bounds in
            if cover.round { UIBezierPath(ovalIn: bounds).addClip() }
            // Fill the square, cropping covers that aren't one.
            let ratio = max(bounds.width / source.size.width, bounds.height / source.size.height)
            let size = CGSize(width: source.size.width * ratio, height: source.size.height * ratio)
            source.draw(
                in: CGRect(
                    x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
                    height: size.height))
        }
        shared.setObject(image, forKey: cover.key as NSString)
        return image
    }

    /// The symbol in white on grey, which reads on the car's light and dark screens and keeps rows
    /// from moving when their cover arrives.
    func placeholder(_ symbol: String) -> UIImage {
        if let image = placeholders[symbol] { return image }
        let image = draw { bounds in
            UIColor(white: 0.45, alpha: 1).setFill()
            UIBezierPath(rect: bounds).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: bounds.height * 0.42, weight: .medium)
            guard
                let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
            else { return }
            glyph.draw(at: CGPoint(x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2))
        }
        placeholders[symbol] = image
        return image
    }

    private func draw(_ drawing: (CGRect) -> Void) -> UIImage {
        let side = CGFloat(pixels) / scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            drawing(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }
}
