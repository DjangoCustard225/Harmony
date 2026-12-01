import SwiftUI

/// An album or artist page opened from the player, in its own navigation stack.
struct PlayerDetailSheet<Content: View>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            // Inside the stack, so the button shows in the page's navigation bar.
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
            }
        }
        .songPrompts()
        .environment(\.appTheme, theme.oled)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
