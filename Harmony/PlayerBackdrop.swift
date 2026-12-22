import SwiftUI

struct PlayerBackdrop: View {
    @EnvironmentObject private var appearance: ArtworkAppearance
    @Environment(\.appTheme) private var theme

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(
                    colors: [theme.playerPrimary, theme.playerSecondary, theme.playerPrimary], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                if let image = appearance.image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .saturation(1.8).blur(radius: 65).opacity(0.55)
                }
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.12), location: 0),
                        .init(color: .black.opacity(0.35), location: 0.5),
                        .init(color: .black.opacity(0.72), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The player's background on iPad and iPhone Duo's inner screen: one deep shade of the cover, so a
/// large screen stays calm around the artwork.
struct QuietPlayerBackdrop: View {
    @EnvironmentObject private var appearance: ArtworkAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var color = Color(white: 0.12)

    var body: some View {
        color.saturation(0.55)
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(0.1), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of: appearance.image, initial: true) { old, image in
                let shade = image.flatMap(CoverColor.page) ?? Color(white: 0.12)
                withAnimation(reduceMotion || old == image ? nil : .easeInOut(duration: 0.5)) { color = shade }
            }
    }
}
