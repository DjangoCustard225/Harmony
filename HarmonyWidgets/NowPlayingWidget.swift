import AppIntents
import HarmonyCore
import SwiftUI
import WidgetKit

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlaying", provider: ContentProvider { $0.nowPlaying == nil }) { entry in
            NowPlayingView(entry: entry)
                .containerBackground(for: .widget) {
                    let song = entry.content.nowPlaying
                    Backdrop(image: entry.image(song?.cover), name: song?.album ?? song?.title ?? "Harmony")
                }
                .widgetURL(WidgetLink.player.url)
        }
        .configurationDisplayName("Now Playing")
        .description("Your music, with controls.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline,
        ])
        .contentMarginsDisabled()
    }
}

struct NowPlayingView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    let entry: ContentEntry

    var body: some View {
        if let song = entry.content.nowPlaying {
            let cover = Cover(image: entry.image(song.cover), name: song.album ?? song.title)
            switch family {
            case .accessoryCircular: circular(song)
            case .accessoryRectangular: rectangular(song)
            case .accessoryInline: Label("\(song.title) · \(song.artist)", systemImage: "music.note")
            case .systemMedium: medium(song, cover)
            case .systemLarge: large(song, cover)
            default:
                if mode == .accented {
                    GlassSmall(cover: cover, title: song.title, subtitle: song.artist) {
                        PlayButton(song: song, size: 46)
                    }
                } else {
                    small(song, cover)
                }
            }
        } else {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "music.note").font(.title2)
                }.accessibilityLabel("Harmony, nothing playing")
            case .accessoryRectangular:
                Label("Nothing playing", systemImage: "music.note").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .accessoryInline: Label("Nothing playing", systemImage: "music.note")
            default: EmptyWidget(symbol: "music.note", title: "Nothing playing")
            }
        }
    }

    // MARK: Home Screen

    /// The cover fills the widget.
    private func small(_ song: WidgetContent.NowPlaying, _ cover: Cover) -> some View {
        cover
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.35), .init(color: .black.opacity(0.55), location: 0.65),
                        .init(color: .black.opacity(0.88), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(2)
                        Text(song.artist).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    PlayButton(song: song, size: 42)
                }
                .padding(14)
            }
    }

    private func medium(_ song: WidgetContent.NowPlaying, _ cover: Cover) -> some View {
        HStack(spacing: 16) {
            cover.aspectRatio(1, contentMode: .fit).coverShape(12)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 0) {
                heading(song)
                Spacer(minLength: 8)
                Controls(song: song, size: 62)
            }
        }
        .padding(16)
    }

    @ViewBuilder private func large(_ song: WidgetContent.NowPlaying, _ cover: Cover) -> some View {
        let upNext = entry.content.upNext
        if upNext.isEmpty {
            VStack(spacing: 14) {
                cover.aspectRatio(1, contentMode: .fit).coverShape(16)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                heading(song).multilineTextAlignment(.center)
                Controls(song: song, size: 66).frame(maxWidth: 230)
            }
            .padding(20)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    cover.frame(width: 128, height: 128).coverShape(12)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 0) {
                        heading(song)
                        Spacer(minLength: 8)
                        Controls(song: song, size: 62)
                    }
                }
                .frame(height: 128)
                Text("Up Next").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                    .padding(.top, 14).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                // The widget is over 40 points shorter on the smallest iPhones.
                ViewThatFits(in: .vertical) {
                    songs(upNext, size: 44, spacing: 10)
                    songs(upNext, size: 36, spacing: 8)
                    songs(upNext, size: 32, spacing: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
        }
    }

    private func songs(_ items: [WidgetContent.Item], size: CGFloat, spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 10) {
                    Cover(image: entry.image(item.cover), name: item.title).frame(width: size, height: size)
                        .coverShape(6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                        Text(item.subtitle ?? " ").font(.caption).foregroundStyle(.white.opacity(0.6))
                    }.lineLimit(1)
                }
                .frame(height: size)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func heading(_ song: WidgetContent.NowPlaying) -> some View {
        VStack(alignment: entry.content.upNext.isEmpty && family == .systemLarge ? .center : .leading, spacing: 2) {
            Text(song.title).font(.headline).foregroundStyle(.white).lineLimit(family == .systemLarge ? 2 : 1)
                .widgetAccentable()
            Text(song.artist).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Lock Screen

    private func circular(_ song: WidgetContent.NowPlaying) -> some View {
        Group {
            if let span = song.span {
                ProgressView(timerInterval: span, countsDown: false) {
                } currentValueLabel: {
                    Image(systemName: "music.note").font(.title3)
                }
            } else {
                ProgressView(value: song.progress) {
                } currentValueLabel: {
                    Image(systemName: "pause.fill").font(.title3)
                }
            }
        }
        .progressViewStyle(.circular)
        .accessibilityLabel("\(song.title) by \(song.artist)")
    }

    private func rectangular(_ song: WidgetContent.NowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title).font(.headline).lineLimit(1).widgetAccentable()
            Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            PlaybackProgress(song: song).progressViewStyle(.linear).padding(.top, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// How far the song has played. It moves by itself while the song plays.
private struct PlaybackProgress: View {
    let song: WidgetContent.NowPlaying

    var body: some View {
        Group {
            if let span = song.span {
                ProgressView(timerInterval: span, countsDown: false) {
                } currentValueLabel: {
                }
            } else {
                ProgressView(value: song.progress)
            }
        }
        .tint(.white).labelsHidden()
        .accessibilityHidden(true)
    }
}

/// Plays or pauses, inside a ring that fills as the song plays.
private struct PlayButton: View {
    @Environment(\.widgetRenderingMode) private var mode
    let song: WidgetContent.NowPlaying
    /// The ring's width.
    let size: CGFloat

    var body: some View {
        // Black turns white on clear and tinted Home Screens, so there the symbol sits on a faint circle.
        let glass = mode == .accented, side = size * 0.74
        Button(intent: TogglePlaybackIntent()) {
            Image(systemName: song.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: side * 0.42, weight: .bold)).foregroundStyle(glass ? .white : .black)
                .offset(x: song.isPlaying ? 0 : side * 0.03)
                .frame(width: side, height: side).background(.white.opacity(glass ? 0.12 : 1), in: Circle())
                .frame(width: size, height: size).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background { PlaybackProgress(song: song).progressViewStyle(.circular) }
        .accessibilityLabel(song.isPlaying ? "Pause" : "Play")
    }
}

private struct Controls: View {
    let song: WidgetContent.NowPlaying
    /// The play button's width.
    let size: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            skip(PreviousSongIntent(), "backward.fill", "Previous song")
            Spacer(minLength: 0)
            PlayButton(song: song, size: size)
            Spacer(minLength: 0)
            skip(NextSongIntent(), "forward.fill", "Next song")
        }
    }

    private func skip(_ intent: some AppIntent, _ symbol: String, _ label: String) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol).font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size * 0.8, height: size).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
