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
    /// Shown until the cover loads, or when there is none. Without one the row is only text.
    var symbol: String?
    var cover: Cover?
    /// Set on rows that play a song, to mark the one playing.
    var songID: String?
    var accessory = CPListItemAccessoryType.none
    /// The row shows a spinner until this returns.
    let action: @MainActor () async -> Void
}

struct CarPlaySection {
    /// Rows side by side: covers with their name below, or compact buttons with a symbol.
    struct Shelf {
        enum Style { case covers, buttons }

        let id: String
        var style = Style.covers
        /// Shown above, and opens everything the shelf has a part of.
        var title: String?
        /// Whether what doesn't fit goes on below, rather than being left out.
        var wraps = false
        var open: (@MainActor () async -> Void)?
    }

    var header: String?
    /// One character for the letter strip beside the list.
    var letter: String?
    var rows: [CarPlayRow]
    /// Shows `rows` as a shelf.
    var shelf: Shelf?
}

/// The top of an album, artist or playlist: its picture, what it is, and buttons.
struct CarPlayHeader {
    struct Button {
        let title: String
        let symbol: String
        let action: @MainActor () async -> Void
    }

    let title: String
    let subtitle: String
    let symbol: String
    var cover: CarPlayRow.Cover?
    let buttons: [Button]
}

/// A button at the top of a page. Buttons with a symbol show only that.
struct CarPlayBarButton {
    let title: String
    var symbol: String?
    let action: @MainActor () async -> Void
}

/// A list on the car's screen that follows the library. Changes update rows in place, since
/// replacing the list's rows scrolls it back to the top while someone is driving.
@MainActor
final class CarPlayPage {
    let template: CPListTemplate
    private let content: () -> [CarPlaySection]
    private let header: () -> CarPlayHeader?
    private let bar: () -> [CarPlayBarButton]
    /// The titles of the buttons at the top now.
    private var barShown: [String] = []
    private var items: [String: CPListItem] = [:]
    private var rows: [String: CarPlayRow] = [:]
    private var layout: [Layout] = []
    /// The cover each row shows now, by row ID.
    private var covers: [String: String] = [:]
    private var loadingCovers: Task<Void, Never>?
    /// Shelves by ID.
    private var shelves: [String: ShownShelf] = [:]
    private var headerShown: HeaderContent?

    private struct Layout: Equatable {
        let header: String?
        let letter: String?
        let shelf: String?
        /// Empty for a shelf, whose covers change without touching the list around it.
        let ids: [String]
    }
    private struct ShownShelf {
        let item: CPListImageRowItem
        /// What it shows now, once its pictures have loaded.
        var shown: [ShelfCover] = []
        /// Loaded pictures by cover, kept for when its albums change.
        var pictures: [String: UIImage] = [:]
    }
    private struct ShelfCover: Equatable {
        let id: String
        let title: String
        let cover: String?
    }
    private struct HeaderContent: Equatable {
        let title: String
        let subtitle: String
        let buttons: [String]
        /// The picture that has loaded, if any.
        var cover: String?
    }

    init(
        title: String, empty: String = "No songs", bar: @escaping () -> [CarPlayBarButton] = { [] },
        header: @escaping () -> CarPlayHeader? = { nil }, content: @escaping () -> [CarPlaySection]
    ) {
        self.bar = bar
        self.header = header
        template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [empty]
        self.content = content
    }

    deinit { loadingCovers?.cancel() }

    func refresh(playing: String?, images: CarPlayImages) {
        update(bar())
        let header = header()
        update(header, images: images)
        let sections = Self.fitted(content())
        var shown: [CarPlayRow] = []
        for section in sections {
            if let shelf = section.shelf {
                update(shelf, rows: section.rows, images: images)
            } else {
                for row in section.rows { update(row, playing: playing, images: images) }
                shown += section.rows
            }
        }
        let layout = sections.map { section in
            Layout(
                header: section.header, letter: section.letter, shelf: section.shelf?.id,
                ids: section.shelf == nil ? section.rows.map(\.id) : [])
        }
        if layout != self.layout {
            self.layout = layout
            template.updateSections(
                sections.map { section in
                    let shelf = section.shelf.flatMap { shelves[$0.id]?.item }
                    return CPListSection(
                        items: shelf.map { [$0] } ?? section.rows.compactMap { items[$0.id] },
                        header: section.header, sectionIndexTitle: section.letter)
                })
            let ids = Set(shown.map(\.id))
            items = items.filter { ids.contains($0.key) }
            rows = rows.filter { ids.contains($0.key) }
            covers = covers.filter { ids.contains($0.key) }
            let shelfIDs = Set(sections.compactMap(\.shelf?.id))
            shelves = shelves.filter { shelfIDs.contains($0.key) }
        }
        load(header: header, shelves: sections.filter { $0.shelf != nil }, rows: shown, images: images)
    }

    /// The buttons look up what they need when tapped, so they're only made again when their titles change.
    private func update(_ bar: [CarPlayBarButton]) {
        guard bar.map(\.title) != barShown else { return }
        barShown = bar.map(\.title)
        template.trailingNavigationBarButtons = bar.map { button in
            let handler: CPBarButtonHandler = { _ in Task { @MainActor in await button.action() } }
            guard let image = button.symbol.flatMap({ UIImage(systemName: $0) }) else {
                return CPBarButton(title: button.title, handler: handler)
            }
            return CPBarButton(image: image, handler: handler)
        }
    }

    private func update(_ header: CarPlayHeader?, images: CarPlayImages) {
        guard let header else {
            if headerShown != nil { template.listHeader = nil }
            headerShown = nil
            return
        }
        // The buttons look up their songs when tapped, so only what's drawn has to be compared.
        let content = HeaderContent(
            title: header.title, subtitle: header.subtitle, buttons: header.buttons.map { $0.title + $0.symbol },
            cover: header.cover == nil ? nil : headerShown?.cover)
        guard content != headerShown else { return }
        let hadCover = headerShown?.cover != nil
        headerShown = content
        let buttons = header.buttons.prefix(CPListTemplateDetailsHeader.maximumActionButtonCount).map { button in
            let image = UIImage(systemName: button.symbol) ?? UIImage()
            let item = CPButton(image: image) { _ in Task { @MainActor in await button.action() } }
            item.title = button.title
            return item
        }
        if let shown = template.listHeader {
            shown.title = header.title
            shown.subtitle = header.subtitle
            shown.actionButtons = buttons
            if hadCover, header.cover == nil {
                shown.thumbnail = CPThumbnailImage(image: images.placeholder(header.symbol, size: .header))
            }
        } else {
            let shown = CPListTemplateDetailsHeader(
                thumbnail: CPThumbnailImage(image: images.placeholder(header.symbol, size: .header)),
                title: header.title,
                subtitle: header.subtitle, actionButtons: buttons)
            // Colours the page from the cover, as on the phone.
            shown.wantsAdaptiveBackgroundStyle = true
            template.listHeader = shown
        }
    }

    private func update(_ shelf: CarPlaySection.Shelf, rows: [CarPlayRow], images: CarPlayImages) {
        let item: CPListImageRowItem
        if let shown = shelves[shelf.id] {
            item = shown.item
            // Redrawn right away, so a tap always opens what's under it.
            if shown.shown != Self.content(rows) { fill(shelf, rows, images: images) }
        } else {
            item =
                switch shelf.style {
                case .covers:
                    CPListImageRowItem(
                        text: shelf.title, imageGridElements: Self.covers(rows, with: [:], images: images),
                        allowsMultipleLines: shelf.wraps)
                case .buttons:
                    CPListImageRowItem(
                        text: shelf.title, condensedElements: Self.buttons(rows, images: images),
                        allowsMultipleLines: shelf.wraps)
                }
            shelves[shelf.id] = ShownShelf(item: item)
        }
        item.handler = { _, completion in
            Task { @MainActor in
                await shelf.open?()
                completion()
            }
        }
        item.listImageRowHandler = { _, index, completion in
            Task { @MainActor in
                if rows.indices.contains(index) { await rows[index].action() }
                completion()
            }
        }
    }

    private func fill(_ shelf: CarPlaySection.Shelf, _ rows: [CarPlayRow], images: CarPlayImages) {
        guard let shown = shelves[shelf.id] else { return }
        shown.item.elements =
            switch shelf.style {
            case .covers: Self.covers(rows, with: shown.pictures, images: images)
            case .buttons: Self.buttons(rows, images: images)
            }
    }

    private static func covers(_ rows: [CarPlayRow], with pictures: [String: UIImage], images: CarPlayImages)
        -> [CPListImageRowItemImageGridElement]
    {
        rows.map { row in
            CPListImageRowItemImageGridElement(
                image: row.cover.flatMap { pictures[$0.key] }
                    ?? images.placeholder(row.symbol ?? "music.note", size: .shelf),
                imageShape: row.cover?.round == true ? .circular : .roundedRectangle, title: row.title,
                accessorySymbolName: nil)
        }
    }

    private static func buttons(_ rows: [CarPlayRow], images: CarPlayImages) -> [CPListImageRowItemCondensedElement] {
        rows.map { row in
            CPListImageRowItemCondensedElement(
                image: images.glyph(row.symbol ?? "music.note"), imageShape: .roundedRectangle, title: row.title,
                subtitle: nil, accessorySymbolName: nil)
        }
    }

    /// What a shelf shows, to compare with what it should.
    private static func content(_ rows: [CarPlayRow]) -> [ShelfCover] {
        rows.map { ShelfCover(id: $0.id, title: $0.title, cover: $0.cover?.key) }
    }

    /// The sections cut to what the car shows, with a song listed twice given an ID for each row.
    private static func fitted(_ sections: [CarPlaySection]) -> [CarPlaySection] {
        var room = CPListTemplate.maximumItemCount
        var seen: [String: Int] = [:]
        return sections.filter { !$0.rows.isEmpty }.prefix(CPListTemplate.maximumSectionCount).compactMap { section in
            var section = section
            if section.shelf != nil {
                // Its covers are all in one row.
                guard room > 0 else { return nil }
                room -= 1
                return section
            }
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
                item.setImage(row.symbol.map { images.placeholder($0) })
            }
        } else {
            item = CPListItem(
                text: row.title, detailText: row.detail, image: row.symbol.map { images.placeholder($0) },
                accessoryImage: nil,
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

    /// Loads missing pictures one at a time, from the top of the page.
    private func load(
        header: CarPlayHeader?, shelves: [CarPlaySection], rows: [CarPlayRow], images: CarPlayImages
    ) {
        let headerCover = header?.cover.flatMap { $0.key == headerShown?.cover ? nil : $0 }
        let shelves = shelves.filter { section in
            section.shelf.map { self.shelves[$0.id]?.shown != Self.content(section.rows) } ?? false
        }
        let missing = rows.filter { row in row.cover.map { $0.key != covers[row.id] } ?? false }
        loadingCovers?.cancel()
        guard headerCover != nil || !shelves.isEmpty || !missing.isEmpty else { return }
        loadingCovers = Task { [weak self] in
            if let headerCover {
                let image = await images.image(headerCover, size: .header)
                guard !Task.isCancelled, let self else { return }
                headerShown?.cover = headerCover.key
                if let image { template.listHeader?.thumbnail = CPThumbnailImage(image: image) }
            }
            for section in shelves {
                guard let shelf = section.shelf else { continue }
                for cover in section.rows.compactMap(\.cover) {
                    guard let self, self.shelves[shelf.id]?.pictures[cover.key] == nil else { continue }
                    let image = await images.image(cover, size: .shelf)
                    self.shelves[shelf.id]?.pictures[cover.key] = image
                    guard !Task.isCancelled else { return }
                }
                guard !Task.isCancelled, let self else { return }
                // All at once, since each change draws the whole shelf again.
                let used = Set(section.rows.compactMap { $0.cover?.key })
                let pictures = (self.shelves[shelf.id]?.pictures ?? [:]).filter { used.contains($0.key) }
                self.shelves[shelf.id]?.pictures = pictures
                fill(shelf, section.rows, images: images)
                self.shelves[shelf.id]?.shown = Self.content(section.rows)
            }
            for row in missing {
                guard let cover = row.cover else { continue }
                let image = await images.image(cover, size: .row)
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
    /// Where a picture goes, which decides how large it's drawn.
    enum Size { case row, shelf, button, header }

    private let scale: CGFloat
    /// Pixels a side.
    private let pixels: [Size: Int]
    private var placeholders: [String: UIImage] = [:]
    /// Covers still on a list somewhere, so songs and albums sharing one share its memory.
    private let shared = NSMapTable<NSString, UIImage>.strongToWeakObjects()

    init(traits: UITraitCollection) {
        // Exactly the size CarPlay asks for: it redraws anything larger at several times the memory.
        let scale = max(traits.displayScale, 3)
        self.scale = scale
        func side(_ size: CGSize, limit: Int) -> Int {
            min(limit, max(80, Int(max(size.width, size.height) * scale)))
        }
        pixels = [
            // Kept small: long lists hold hundreds of covers in memory.
            .row: side(CPListItem.maximumImageSize, limit: 180),
            .shelf: side(CPListImageRowItemImageGridElement.maximumImageSize, limit: 360),
            .button: side(CPListImageRowItemCondensedElement.maximumImageSize, limit: 180),
            .header: side(CPThumbnailImage.maximumImageSize(forAspectRatio: 1), limit: 720),
        ]
    }

    func image(_ cover: CarPlayRow.Cover, size place: Size) async -> UIImage? {
        let pixels = pixels[place] ?? 180
        let key = "\(cover.key):\(pixels):\(cover.round)" as NSString
        if let image = shared.object(forKey: key) { return image }
        guard let source = await cover.load(pixels), source.size.width > 0, source.size.height > 0 else { return nil }
        let image = draw(pixels) { bounds in
            if cover.round { UIBezierPath(ovalIn: bounds).addClip() }
            // Fill the square, cropping covers that aren't one.
            let ratio = max(bounds.width / source.size.width, bounds.height / source.size.height)
            let size = CGSize(width: source.size.width * ratio, height: source.size.height * ratio)
            source.draw(
                in: CGRect(
                    x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
                    height: size.height))
        }
        shared.setObject(image, forKey: key)
        return image
    }

    /// The symbol in white on grey, which reads on the car's light and dark screens and keeps rows
    /// from moving when their cover arrives.
    func placeholder(_ symbol: String, size: Size = .row) -> UIImage {
        let pixels = pixels[size] ?? 180
        let key = "\(symbol):\(pixels)"
        if let image = placeholders[key] { return image }
        let image = draw(pixels) { bounds in
            UIColor(white: 0.45, alpha: 1).setFill()
            UIBezierPath(rect: bounds).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: bounds.height * 0.42, weight: .medium)
            guard
                let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
            else { return }
            glyph.draw(at: CGPoint(x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2))
        }
        placeholders[key] = image
        return image
    }

    /// The symbol alone, for buttons: black on the car's light screens and white on its dark ones.
    func glyph(_ symbol: String) -> UIImage {
        let key = "glyph:\(symbol)"
        if let image = placeholders[key] { return image }
        let asset = UIImageAsset()
        for (style, color) in [(UIUserInterfaceStyle.light, UIColor.black), (.dark, .white)] {
            let image = draw(pixels[.button] ?? 180) { bounds in
                let configuration = UIImage.SymbolConfiguration(pointSize: bounds.height * 0.55, weight: .medium)
                guard
                    let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                        .withTintColor(color, renderingMode: .alwaysOriginal)
                else { return }
                glyph.draw(at: CGPoint(x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2))
            }
            asset.register(image, with: traits(style))
        }
        let image = asset.image(with: traits(.dark))
        placeholders[key] = image
        return image
    }

    private func traits(_ style: UIUserInterfaceStyle) -> UITraitCollection {
        UITraitCollection {
            $0.displayScale = scale
            $0.userInterfaceStyle = style
        }
    }

    private func draw(_ pixels: Int, _ drawing: (CGRect) -> Void) -> UIImage {
        let side = CGFloat(pixels) / scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            drawing(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }
}

/// Search on the car's screen, where the car allows a keyboard.
@MainActor
final class CarPlaySearch: NSObject {
    let template = CPSearchTemplate()
    private let images: CarPlayImages
    private let find: (String) async -> [CarPlayRow]
    private let showAll: ([CarPlayRow]) async -> Void
    private var rows: [CarPlayRow] = []
    private var items: [CPListItem] = []
    private var loadingCovers: Task<Void, Never>?
    /// The latest text typed; results for earlier text are left out.
    private var search = 0

    init(
        images: CarPlayImages, find: @escaping (String) async -> [CarPlayRow],
        showAll: @escaping ([CarPlayRow]) async -> Void
    ) {
        self.images = images
        self.find = find
        self.showAll = showAll
        super.init()
        template.delegate = self
    }

    deinit { loadingCovers?.cancel() }

    func results(for text: String) async -> [CPListItem] {
        search += 1
        let current = search
        loadingCovers?.cancel()
        let found = await find(text)
        guard current == search else { return items }
        rows = Array(found.prefix(CPListTemplate.maximumItemCount))
        items = rows.map { row in
            CPListItem(text: row.title, detailText: row.detail, image: row.symbol.map { images.placeholder($0) })
        }
        loadingCovers = Task { [weak self, rows, items, images] in
            for (row, item) in zip(rows, items) {
                guard let cover = row.cover else { continue }
                let image = await images.image(cover, size: .row)
                guard !Task.isCancelled, self != nil else { return }
                if let image { item.setImage(image) }
            }
        }
        return items
    }

    func select(_ item: CPListItem) async {
        guard let index = items.firstIndex(where: { $0 === item }), rows.indices.contains(index) else { return }
        await rows[index].action()
    }
}

extension CarPlaySearch: CPSearchTemplateDelegate {
    func searchTemplate(
        _ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        Task { completionHandler(await results(for: searchText)) }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem, completionHandler: @escaping () -> Void
    ) {
        Task {
            await select(item)
            completionHandler()
        }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        Task { await showAll(rows) }
    }
}
