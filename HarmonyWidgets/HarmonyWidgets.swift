import HarmonyCore
import SwiftUI
import WidgetKit

@main
struct HarmonyWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        RecentlyAddedWidget()
        FavoritesWidget()
    }
}

struct ContentEntry: TimelineEntry {
    let date: Date
    var content: WidgetContent
    var folder = SharedContainer.widgets

    func image(_ name: String?) -> UIImage? {
        guard let folder, let name else { return nil }
        return UIImage(contentsOfFile: folder.appendingPathComponent(name).path)
    }

    /// Shown in the widget gallery before there's any music.
    static let sample = ContentEntry(
        date: .now,
        content: WidgetContent(
            nowPlaying: .init(
                title: "Glass Satellites", artist: "Lumen Drift", album: "Glass Satellites", cover: nil, duration: 220,
                elapsed: 80, date: .now, isPlaying: false),
            upNext: [
                .init(title: "Afterglow Drive", subtitle: "Lumen Drift"),
                .init(title: "Paper Moons", subtitle: "Mira Solenne"),
                .init(title: "Coastline 1987", subtitle: "Neon Harbor"),
                .init(title: "Lanterns", subtitle: "The Hollow Pines"),
            ], recent: albums, favorites: albums), folder: nil)
    private static let albums: [WidgetContent.Item] = [
        .init(title: "Glass Satellites", subtitle: "Lumen Drift"),
        .init(title: "Paper Moons", subtitle: "Mira Solenne"),
        .init(title: "Night Drive Atlas", subtitle: "Neon Harbor"),
        .init(title: "Northern Hours", subtitle: "The Hollow Pines"),
        .init(title: "Afterimage", subtitle: "Velvet Static"),
        .init(title: "Rainroom", subtitle: "Kaito Rivers"),
    ]
}

/// The app reloads the widgets whenever something they show changes, so a timeline only has to
/// cover the song running out after iOS has closed the app.
struct ContentProvider: TimelineProvider {
    let isEmpty: (WidgetContent) -> Bool

    func placeholder(in context: Context) -> ContentEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (ContentEntry) -> Void) {
        let entry = ContentEntry(date: .now, content: .load())
        completion(context.isPreview && isEmpty(entry.content) ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ContentEntry>) -> Void) {
        let entry = ContentEntry(date: .now, content: .load())
        var entries = [entry]
        if let song = entry.content.nowPlaying, let end = song.span?.upperBound {
            var stopped = entry.content
            stopped.nowPlaying?.isPlaying = false
            stopped.nowPlaying?.elapsed = song.duration
            entries = end > entry.date ? [entry] : []
            entries.append(ContentEntry(date: max(end, entry.date), content: stopped))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}
