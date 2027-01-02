import SwiftUI

/// Something that went wrong or needs reading, shown as an alert.
struct Notice {
    let title: String
    var message = ""

    init(_ title: String, _ message: String = "") {
        self.title = title
        self.message = message
    }

    init(_ title: String, _ error: Error) { self.init(title, error.localizedDescription) }

    /// Only one thing can change the library at a time.
    static let busy = Notice("Library Is Updating", "Try again once Harmony has finished.")
}

/// A few words saying that something worked, which go away by themselves.
struct Confirmation: Identifiable {
    let id = UUID()
    let text: String
    let symbol: String
}

/// Where messages show. The player is a window of its own above the pages, so both have them.
enum MessagePlace: Equatable {
    case pages
    /// The player reaches behind the status bar, which is this tall.
    case player(statusBar: CGFloat)

    var isPlayer: Bool { self != .pages }
}

extension View {
    /// Shows `AppStore.notice` and `AppStore.confirmation`, in whichever of the two places can be seen.
    func storeMessages(in place: MessagePlace) -> some View { modifier(StoreMessages(place: place)) }
}

private struct StoreMessages: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface
    let place: MessagePlace

    func body(content: Content) -> some View {
        @Bindable var store = store
        let isActive = interface.expanded == place.isPlayer
        content
            .overlay { ConfirmationBanner(place: place, isActive: isActive) }
            .alert(
                store.notice?.title ?? "", isPresented: isActive ? $store.notice.isPresent() : .constant(false),
                presenting: store.notice
            ) { _ in
                Button("OK", role: .cancel) { store.notice = nil }
            } message: {
                Text($0.message)
            }
    }
}

/// A view of its own, so a confirmation doesn't redraw the pages under it.
private struct ConfirmationBanner: View {
    @Environment(AppStore.self) private var store
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let place: MessagePlace
    let isActive: Bool

    var body: some View {
        let shown = isActive ? store.confirmation : nil
        GeometryReader { geometry in
            ZStack {
                if let shown { banner(shown) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: place.isPlayer ? nil : bottom(in: geometry.size.height), alignment: .bottom)
            .offset(x: place.isPlayer ? 0 : store.miniPlayer.bar.map { $0.midX - geometry.size.width / 2 } ?? 0)
            .padding(.top, top)
            .animation(.spring(duration: 0.4, bounce: 0.2), value: shown?.id)
        }
        .ignoresSafeArea(.container, edges: place.isPlayer ? [] : .vertical)
        .sensoryFeedback(.success, trigger: shown?.id) { _, new in new != nil }
        .task(id: shown?.id) {
            guard let shown else { return }
            AccessibilityNotification.Announcement(shown.text).post()
            // Longer ones take longer to read.
            let time = 1.6 + Double(shown.text.count) * 0.025
            guard (try? await Task.sleep(for: .seconds(time))) != nil else { return }
            if store.confirmation?.id == shown.id { store.confirmation = nil }
        }
    }

    /// Below the player's handle.
    private var top: CGFloat {
        if case .player(let statusBar) = place { statusBar + 24 } else { 0 }
    }

    private func banner(_ shown: Confirmation) -> some View {
        Label(shown.text, systemImage: shown.symbol)
            .font(.subheadline.weight(.medium)).lineLimit(2).padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule).padding(.horizontal, 24)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onTapGesture { store.confirmation = nil }
            .transition(
                reduceMotion
                    ? .opacity
                    : .offset(y: place.isPlayer ? -24 : 24).combined(with: .opacity).combined(
                        with: .scale(scale: 0.9))
            )
            .id(shown.id)
    }

    /// Just above the mini player, or the tab bar without one, and never behind the keyboard.
    private func bottom(in height: CGFloat) -> CGFloat {
        max(0, min(store.miniPlayer.bar?.minY ?? height - (navigation?.hasSidebar == true ? 34 : 88), height) - 12)
    }
}
