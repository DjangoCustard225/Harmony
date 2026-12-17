import SwiftUI
import HarmonyCore

@main
struct HarmonyApp: App {
    @State private var store = AppStore.shared
    @AppStorage("appearance") private var appearance = AppearanceMode.dark

    /// The tab bar's glass turns dark over dark pages by itself, fading as they slide under it. A
    /// SwiftUI tint doesn't follow it, so the selected tab takes the label colour from UIKit, which does.
    init() {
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
                .environmentObject(store.player)
                .environmentObject(store.player.interface)
                .environmentObject(store.appearance)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { _, mode in mode.apply() }
                // No scroll bars anywhere; this reaches every scroll view and list, sheets included.
                .scrollIndicators(.never)
        }
    }
}

private enum AppTab: Hashable {
    case library, browse, settings, search
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var interface: PlaybackInterfaceState
    @EnvironmentObject private var appearance: ArtworkAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = AppTab.library
    @State private var searchQuery = ""
    @State private var searchPresented = false

    var body: some View {
        @Bindable var store = store
        appContent
            .musicImporter()
            .task { await store.launch() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                // Pick up files added to linked folders (for example in iCloud Drive) while away.
                case .active:
                    Task {
                        await store.rescanLinkedFolders()
                        // iOS may have removed downloaded songs to free up space while away.
                        store.watchDownloads()
                    }
                // A long import may be suspended with the app; keep what it has added so far.
                case .background: store.saveLibrary()
                default: break
                }
            }
            .onOpenURL { url in Task { await store.importFiles([url]) } }
            .overlay(alignment: .top) {
                if store.importShowsProgress {
                    HStack {
                        ProgressView(); Text(store.importProgress)
                    }
                    .padding().glassEffect().padding(.top, 8)
                }
            }
            .background {
                PlayerPresentation(store: store, isPresented: interface.expanded, reduceMotion: reduceMotion)
            }
            .allowsHitTesting(!interface.expanded)
            .accessibilityHidden(interface.expanded)
            .background(AppBackground())
            .alert(
                "Harmony", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })
            ) {
                Button("OK", role: .cancel) { store.notice = nil }
            } message: {
                Text(store.notice ?? "")
            }
            // Song menus in the player's sheets present their own prompts.
            .songPrompts(isActive: !interface.expanded)
            .environment(\.appTheme, appearance.theme.oled)
            .tint(appearance.theme.oled.accent)
            .task(id: "\(interface.expanded):\(store.sessionID):\(interface.current?.coverArt ?? "")") {
                guard !interface.expanded else { return }
                await appearance.update(
                    coverArt: interface.current?.coverArt, library: store.library, cache: store.artwork,
                    reduceMotion: reduceMotion)
            }
    }

    private var appContent: some View {
        TabView(selection: $selection) {
            Tab("Library", systemImage: "music.note.square.stack", value: AppTab.library) {
                AlbumNavigationStack(isActive: selection == .library && !interface.expanded) { LibraryHomeView() }
            }
            Tab("Browse", systemImage: "folder", value: .browse) {
                AlbumNavigationStack(isActive: selection == .browse && !interface.expanded) { BrowseView() }
            }
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                NavigationStack { SettingsView() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: .search, role: .search) {
                AlbumNavigationStack(isActive: selection == .search && !interface.expanded) {
                    MusicSearchView(query: $searchQuery)
                }
                .searchable(
                    text: $searchQuery, isPresented: $searchPresented, prompt: "Albums, artists, tracks"
                )
            }
        }
        .tabViewSearchActivation(.searchTabSelection)
        .onChange(of: selection) { _, tab in
            if tab != .search { searchPresented = false }
        }
        // Settings has no library pages, so pages opened from the player go to Library.
        .onChange(of: store.pageRequest) { _, page in
            if page != nil, selection == .settings { selection = .library }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: interface.current != nil) {
            MiniPlayer()
        }
    }
}
