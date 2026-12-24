import HarmonyCore
import SwiftUI
import WidgetKit

struct RecentlyAddedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecentlyAdded", provider: ContentProvider { $0.recent.isEmpty }) { entry in
            CollectionView(
                entry: entry, items: entry.content.recent, title: "Recently Added", symbol: "square.stack",
                empty: "No music yet")
        }
        .configurationDisplayName("Recently Added")
        .description("The newest albums in your library.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

struct FavoritesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Favorites", provider: ContentProvider { $0.favorites.isEmpty }) { entry in
            CollectionView(
                entry: entry, items: entry.content.favorites, title: "Favorites", symbol: "star",
                empty: "No favorites yet")
        }
        .configurationDisplayName("Favorites")
        .description("Your starred albums, playlists and artists.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

/// Covers that open their page: one filling the small widget, a row of three, or two rows of three or six.
private struct CollectionView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    let entry: ContentEntry
    let items: [WidgetContent.Item]
    let title: String
    let symbol: String
    let empty: String

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyWidget(symbol: symbol, title: empty)
            } else if family == .systemSmall {
                small(items[0]).widgetURL(items[0].link?.url)
            } else {
                grid(rows: family == .systemMedium ? 1 : 2, columns: family == .systemExtraLarge ? 6 : 3)
            }
        }
        .containerBackground(for: .widget) {
            Backdrop(image: entry.image(items.first?.cover), name: items.first?.title ?? title)
        }
    }

    @ViewBuilder private func small(_ item: WidgetContent.Item) -> some View {
        let cover = Cover(image: entry.image(item.cover), name: item.title)
        if mode == .accented {
            GlassSmall(cover: cover, title: item.title, subtitle: item.subtitle ?? " ") {
                Image(systemName: symbol + ".fill").font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9)).accessibilityLabel(title)
            }
        } else {
            filled(item, cover)
        }
    }

    private func filled(_ item: WidgetContent.Item, _ cover: Cover) -> some View {
        cover
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.35),
                        .init(color: .black.opacity(0.85), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .topLeading) {
                Label(title, systemImage: symbol + ".fill").font(.caption2.weight(.semibold))
                    .labelStyle(.titleAndIcon).foregroundStyle(.white.opacity(0.9)).padding(14)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(2)
                    Text(item.subtitle ?? " ").font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }.padding(14)
            }
            .accessibilityElement(children: .combine)
    }

    private func grid(rows: Int, columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows > 1 {
                Label(title, systemImage: symbol + ".fill").font(.headline).foregroundStyle(.white)
                    .widgetAccentable().accessibilityAddTraits(.isHeader)
            }
            ForEach(0..<rows, id: \.self) { row in
                if rows > 1 { Spacer(minLength: 8) }
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < items.count {
                            Link(destination: (items[index].link ?? .player).url) { tile(items[index]) }
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
        .padding(rows > 1 ? 18 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tile(_ item: WidgetContent.Item) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Cover(image: entry.image(item.cover), name: item.title)
                .aspectRatio(1, contentMode: .fit).coverShape(10)
                .shadow(color: .black.opacity(0.3), radius: 5, y: 3).padding(.bottom, 5)
            Text(item.title).font(.caption.weight(.semibold)).foregroundStyle(.white)
            Text(item.subtitle ?? " ").font(.caption2).foregroundStyle(.white.opacity(0.7))
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
