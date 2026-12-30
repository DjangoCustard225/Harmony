import SwiftUI

extension EnvironmentValues {
    /// The height of the tab bar and the mini player at their tallest, measured by the page's navigation stack.
    @Entry fileprivate var barsHeight: CGFloat = 0
}

extension View {
    /// Lets the keyboard cover a scrolling page, with room at its end to scroll everything into view. Otherwise iOS 27
    /// shortens the page, and a list's rows drop and jump back when the keyboard leaves as a search closes.
    func keyboardCovers() -> some View { modifier(KeyboardCovers(room: 0, regions: .keyboard, edges: .bottom)) }
}

private struct KeyboardCovers: ViewModifier {
    @State private var keyboard: CGFloat = 0
    @State private var keyboardRoom: CGFloat = 0
    let room: CGFloat
    let regions: SafeAreaRegions
    let edges: Edge.Set

    func body(content: Content) -> some View {
        content.contentMargins(.bottom, max(room, keyboardRoom), for: .scrollContent)
            // As in Apple's apps, so the keyboard isn't in the way of what was found.
            .scrollDismissesKeyboard(.immediately)
            .ignoresSafeArea(regions, edges: edges)
            .background {
                Color.clear.onGeometryChange(for: CGFloat.self) {
                    $0.safeAreaInsets.bottom
                } action: {
                    keyboard = $0
                }
            }
            .task(id: keyboard) {
                // Making room while the keyboard rises shows a scrolled list in the wrong place for a frame.
                if keyboard > 0 {
                    guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
                }
                keyboardRoom = keyboard
            }
    }
}

extension View {
    /// Measures the bars at the bottom of a navigation stack for its pages. See `steadyBottom`.
    func measuresBottomBars() -> some View { modifier(BottomBarsReader()) }

    /// Gives a scrolling page room for the tab bar and the mini player that stays the same while they shrink and
    /// grow. If it followed them, a page would stop short of its end when the bars shrink, and jump up once they
    /// grow back. A photo that stretches with its page would also come loose from the top of the screen.
    func steadyBottom(ignoring edges: Edge.Set = .bottom) -> some View { modifier(SteadyBottom(edges: edges)) }
}

private struct SteadyBottom: ViewModifier {
    @Environment(\.barsHeight) private var height
    let edges: Edge.Set

    func body(content: Content) -> some View {
        content.modifier(KeyboardCovers(room: height, regions: .all, edges: edges))
    }
}

private struct BottomBarsReader: ViewModifier {
    @Environment(PlaybackInterfaceState.self) private var interface
    @Environment(AppNavigation.self) private var navigation
    @State private var height: CGFloat = 0
    private struct Bars: Equatable {
        let page: CGSize
        let height: CGFloat
    }

    func body(content: Content) -> some View {
        // Without the mini player the bar keeps its height as it shrinks. The player beside a sidebar does too, and
        // rises with the keyboard while searching, which shouldn't stay as room at the end of the page.
        let shrinks = interface.hasSong && !navigation.hasSidebar
        content.environment(\.barsHeight, height)
            .background {
                Color.clear
                    .onGeometryChange(for: Bars.self) {
                        Bars(page: $0.size, height: $0.safeAreaInsets.bottom)
                    } action: { old, new in
                        height = shrinks && old.page.width == new.page.width ? max(height, new.height) : new.height
                    }
                    .ignoresSafeArea(.keyboard)
            }
    }
}
