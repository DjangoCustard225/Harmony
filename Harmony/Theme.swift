import SwiftUI

enum Theme {
    static let background = Color(red: 0.035, green: 0.045, blue: 0.05)
    static let surface = Color(red: 0.075, green: 0.09, blue: 0.10)
    static let elevated = Color(red: 0.115, green: 0.13, blue: 0.14)
    static let defaultAccent = Color.white
    static let secondary = Color(red: 0.59, green: 0.65, blue: 0.63)
    static let border = Color.white.opacity(0.08)
    static let artworkCornerRadius: CGFloat = 3
    static let playerArtworkCornerRadius: CGFloat = 10
}

/// The app's text styles, so the same thing looks the same on every page. The sizes are Apple Music's.
extension Font {
    /// The name of a song, playlist or folder in a list, and what's written below it.
    static let rowTitle = Font.callout
    static let rowDetail = Font.footnote
    /// The same below a cover in a grid or on a shelf.
    static let cardTitle = Font.footnote
    static let cardDetail = Font.footnote
    /// The heading above part of a page.
    static let sectionTitle = Font.title3.weight(.semibold)
}

extension View {
    func pageBackground() -> some View { modifier(PageBackground()) }

    /// Standard margins for the content of a scrolling page, plus the status-bar tap that scrolls it to the top.
    func scrollPageContent(vertical: CGFloat = 12) -> some View {
        modifier(ScrollPageContent(vertical: vertical))
    }
}

private struct ScrollPageContent: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let vertical: CGFloat

    func body(content: Content) -> some View {
        // In line with the page's title, which iOS moves in a little on iPad.
        content.padding(.horizontal, sizeClass == .regular ? 20 : 16).padding(.vertical, vertical)
            .frame(maxWidth: .infinity)
            .background { NativeScrollToTop().frame(width: 0, height: 0) }
    }
}

/// A hairline between list rows, indented to line up with the row's text.
struct RowDivider: View {
    @Environment(\.appTheme) private var theme
    var inset: CGFloat = 0
    var body: some View { Divider().overlay(theme.border).padding(.leading, inset) }
}

private struct PageBackground: ViewModifier {
    /// Only known inside `searchable`, so pages with a search field use this modifier before that one.
    @Environment(\.isSearching) private var isSearching
    @State private var closesSearch = false

    func body(content: Content) -> some View {
        content.background(AppBackground()).scrollContentBackground(.hidden).scrollEdgeEffectStyle(.soft, for: .all)
            .scrollIndicators(.never)
            .toolbarMinimizationBehavior(closesSearch ? .never : .onScrollDown, for: .navigationBar)
            // Closing a search over a shrunk bar loses its title and buttons (iOS 27), so the bar opens up meanwhile.
            .onChange(of: isSearching) { closesSearch = !isSearching }
            .task(id: closesSearch) {
                guard closesSearch, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                closesSearch = false
            }
            // The top bar shrinks on scroll, but the page's insets stay put. Otherwise a swipe back that starts
            // with a shrunk bar loops forever (iOS 27): new insets move the scroll offset, which resizes the bar.
            .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .navigationBar)
    }
}
