import SwiftUI
import WidgetKit

/// A cover, or a coloured tile when the music has none.
struct Cover: View {
    @Environment(\.widgetRenderingMode) private var mode
    let image: UIImage?
    /// Picks the tile's colour, so an album keeps its own.
    let name: String

    var body: some View {
        // Links ignore taps on a bare picture, so it sits between a solid base and a layer too faint to see.
        base.overlay {
            if let image {
                // Keeps its colours on tinted and clear Home Screens.
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
            } else {
                GeometryReader { geometry in
                    ZStack {
                        if mode != .accented {
                            LinearGradient(
                                colors: Self.colors(name), startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                        Image(systemName: "music.note")
                            .font(.system(size: min(geometry.size.width, geometry.size.height) * 0.36, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
        }
        .overlay { Color.black.opacity(0.01) }
        .clipped()
        .accessibilityHidden(true)
    }

    /// Solid colours all turn white on clear and tinted Home Screens, where the note would be lost.
    private var base: Color { mode == .accented && image == nil ? .white.opacity(0.15) : Color(white: 0.16) }

    static func colors(_ name: String) -> [Color] {
        let hue = Double(name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        return [
            Color(hue: hue, saturation: 0.6, brightness: 0.85),
            Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.4),
        ]
    }
}

/// A small widget on clear and tinted Home Screens. Those paint everything but pictures in one colour, so
/// text can't sit on a darkened cover.
struct GlassSmall<Corner: View>: View {
    let cover: Cover
    let title: String
    let subtitle: String
    @ViewBuilder var corner: Corner

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .top, spacing: 8) {
                cover.aspectRatio(1, contentMode: .fit).coverShape(10)
                Spacer(minLength: 0)
                corner
            }
            Spacer(minLength: 8)
            Text(title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).widgetAccentable()
            Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

extension View {
    func coverShape(_ radius: CGFloat) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(
                    .white.opacity(0.12), lineWidth: 0.5)
            }
    }
}

/// The cover's colours, blurred and darkened enough for white text over any of them.
struct Backdrop: View {
    let image: UIImage?
    let name: String

    var body: some View {
        Color.black.overlay {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: Cover.colors(name), startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .scaleEffect(1.4).blur(radius: 36, opaque: true).saturation(1.35)
        }
        .overlay {
            LinearGradient(colors: [.black.opacity(0.38), .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }
}

struct EmptyWidget: View {
    let symbol: String
    let title: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title.weight(.medium)).foregroundStyle(.white.opacity(0.55))
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
        }
        .multilineTextAlignment(.center).padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
