import SwiftUI
import HarmonyCore
import Intents

@main
struct HarmonyApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = AppStore.shared
    @State private var navigation = AppNavigation()
    @AppStorage("appearance") private var appearance = AppearanceMode.dark

    /// The tab bar's glass turns dark over dark pages by itself, fading as they slide under it. A
    /// SwiftUI tint doesn't follow it, so the selected tab takes the label colour from UIKit, which does.
    init() {
        // A widget's button can start the app without its window.
        WidgetPublisher.shared.start()
        #if SIRI
            SiriSetup.shared.start()
        #endif
        let bar = UITabBarAppearance()
        for layout in [
            bar.stackedLayoutAppearance, bar.inlineLayoutAppearance, bar.compactInlineLayoutAppearance,
        ] {
            layout.selected.iconColor = .label
            layout.selected.titleTextAttributes = [.foregroundColor: UIColor.label]
        }
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(navigation)
                .environment(store.player.interface)
                .environment(store.appearance)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { _, mode in mode.apply() }
                // No scroll bars anywhere; this reaches every scroll view and list, sheets included.
                .scrollIndicators(.never)
        }
        .commands { PlaybackCommands(player: store.player, navigation: navigation) }
    }
}

/// Takes requests from Siri, which can start Harmony without its window.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? { SiriRequestHandler() }
}

/// The iPad menu bar's Controls menu, and shortcuts for a hardware keyboard.
private struct PlaybackCommands: Commands {
    let player: PlayerStore
    let navigation: AppNavigation

    var body: some Commands {
        CommandMenu("Controls") {
            Button("Play or Pause", systemImage: "playpause") { player.toggle() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Next Song", systemImage: "forward.end") { player.next() }.keyboardShortcut(.rightArrow)
            Button("Previous Song", systemImage: "backward.end") { player.previous() }.keyboardShortcut(.leftArrow)
            Divider()
            Button("Shuffle", systemImage: "shuffle") { player.toggleShuffle() }.keyboardShortcut("s")
            Button("Repeat", systemImage: "repeat") { player.cycleRepeat() }.keyboardShortcut("r")
            Divider()
            Button("Show or Hide Player", systemImage: "play.square") {
                player.expanded = !player.expanded && player.current != nil
            }.keyboardShortcut("p")
            Button("Search", systemImage: "magnifyingglass") {
                player.expanded = false
                navigation.search()
            }.keyboardShortcut("f")
        }
    }
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlaybackInterfaceState.self) private var interface
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @State private var searchQuery = ""
    @State private var wasAway = true

    /// iPad, and iPhone Duo's inner screen. Large iPhones on their side are wide but too short.
    private var hasSidebar: Bool { width == .regular && height == .regular }

    var body: some View {
        appContent
            .musicImporter()
            .task { await store.launch() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    let wasAway = wasAway
                    self.wasAway = false
                    Task { await store.resume(wasAway: wasAway) }
                // A long import may be suspended with the app; keep what it has added so far.
                case .background:
                    wasAway = true
                    store.saveLibrary()
                default: break
                }
            }
            .onOpenURL { url in
                Task {
                    if let link = WidgetLink(url) {
                        await store.open(link)
                    } else if url.isFileURL {
                        await store.importFiles([url])
                    }
                }
            }
            .overlay(alignment: .top) { ImportBanner().padding(.top, hasSidebar ? 72 : 8) }
            .playerPresentation()
            .background(AppBackground())
            .noticeAlert()
            .environment(\.appTheme, .library)
            .environment(\.wideLayout, width == .regular || height == .compact)
            .onChange(of: hasSidebar, initial: true) { _, visible in
                navigation.setSidebar(visible, playlists: store.playlists)
            }
            .tint(AppTheme.library.accent)
    }

    private var searchTab: some TabContent<AppTab> {
        Tab("Search", systemImage: "magnifyingglass", value: AppTab.search) {
            AlbumNavigationStack(tab: .search) { MusicSearchView(query: $searchQuery) }
        }
    }

    private var appContent: some View {
        @Bindable var navigation = navigation
        return TabView(selection: $navigation.tab) {
            if hasSidebar { searchTab }
            // Beside the sidebar's own links, this tab only has the newest albums.
            Tab(
                navigation.hasSidebar ? "Recently Added" : "Library",
                systemImage: navigation.hasSidebar ? "clock" : "music.note.square.stack", value: AppTab.library
            ) {
                AlbumNavigationStack(tab: .library) { LibraryHomeView() }
            }
            Tab("Browse", systemImage: "folder", value: .browse) {
                AlbumNavigationStack(tab: .browse) { BrowseView() }
            }
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                NavigationStack { SettingsView() }.tint(AppTheme.library.accent).measuresBottomBars()
                    .floatingPlayer()
                    .reportsTabBarPlacement(for: .settings)
            }
            // Pinned to the bottom of the sidebar instead.
            .defaultVisibility(.hidden, for: .sidebar)
            // Last in the tab bar, as in Apple Music, but first in the sidebar.
            if !hasSidebar { searchTab }
            TabSection("Library") {
                ForEach(LibrarySection.allCases.filter { $0 != .playlists }) { section in
                    Tab(section.title, systemImage: section.symbol, value: AppTab.section(section)) {
                        AlbumNavigationStack(tab: .section(section)) { section.destination }
                    }
                }
            }
            .hidden(!navigation.showsSections)
            TabSection("Playlists") {
                Tab("All Playlists", systemImage: "square.grid.2x2", value: AppTab.section(.playlists)) {
                    AlbumNavigationStack(tab: .section(.playlists)) { PlaylistsView() }
                }
                ForEach(store.playlists) { playlist in
                    Tab(playlist.name, systemImage: "music.note.list", value: AppTab.playlist(playlist.id)) {
                        AlbumNavigationStack(tab: .playlist(playlist.id)) {
                            PlaylistDetailView(playlistID: playlist.id)
                        }
                    }
                }
            }
            .sectionActions {
                Button("New Playlist", systemImage: "plus") { store.newPlaylistRequest = [] }
            }
            .hidden(!navigation.showsSections)
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultTabBarPlacement(.sidebar)
        .tabViewSidebarBottomBar {
            Button {
                navigation.tab = .settings
            } label: {
                Label("Settings", systemImage: "gearshape").foregroundStyle(.primary)
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(.primary.opacity(navigation.tab == .settings ? 0.14 : 0), in: .capsule)
                    .contentShape(.capsule)
                    .padding(.horizontal, 20)
            }
            .buttonStyle(.plain).accessibilityAddTraits(navigation.tab == .settings ? .isSelected : [])
        }
        // The sidebar writes the selected row in white over the tint, so it can't be the white accent.
        .tint(hasSidebar && !navigation.topBarShown ? Color(white: 0.5) : AppTheme.library.accent)
        .onChange(of: navigation.tab) { _, tab in
            if tab != .search { navigation.searching = false }
        }
        // Settings has no library pages, so pages opened from the player go to Library.
        .onChange(of: store.pageRequest) { _, page in
            if page != nil, navigation.tab == .settings { navigation.tab = .library }
        }
        .onChange(of: store.playlists) { _, playlists in
            if case .playlist(let id) = navigation.tab, !playlists.contains(where: { $0.id == id }) {
                navigation.tab = .section(.playlists)
            }
        }
        .modifier(BarFolding())
        .tabViewBottomAccessory(isEnabled: interface.hasSong && !navigation.hasSidebar) {
            MiniPlayer()
        }
    }
}

/// The bars at the bottom fold together as a page scrolls down. iOS holds the page still for a few frames while it
/// folds them, which shows on artist and album pages, where the picture moves too, so there they stay as they are.
private struct BarFolding: ViewModifier {
    @Environment(AppNavigation.self) private var navigation
    func body(content: Content) -> some View {
        content.tabBarMinimizeBehavior(navigation.showsPicture ? .never : .onScrollDown)
    }
}

/// How an import is going. Apart from the root view, which would otherwise be redrawn for every song.
private struct ImportBanner: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if store.importShowsProgress {
            HStack {
                ProgressView(); Text(store.importProgress)
            }
            .padding().glassEffect()
        }
    }
}

extension View {
    /// Shows `AppStore.notice`.
    fileprivate func noticeAlert() -> some View { modifier(NoticeAlert()) }
}

private struct NoticeAlert: ViewModifier {
    @Environment(AppStore.self) private var store
    func body(content: Content) -> some View {
        @Bindable var store = store
        content.alert("Harmony", isPresented: $store.notice.isPresent()) {
            Button("OK", role: .cancel) { store.notice = nil }
        } message: {
            Text(store.notice ?? "")
        }
    }
}
