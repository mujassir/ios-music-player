import StoreKit
import SwiftUI

#if os(iOS)
import AVKit
import UIKit
import UniformTypeIdentifiers
#elseif os(macOS)
import AppKit
#endif

/// The app's colour scheme: follow the system, or always light or dark.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    #if os(iOS)
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
    #elseif os(macOS)
    /// On the Mac the whole app follows, the menu bar panel included.
    @MainActor
    func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    #endif
}

/// Applies the saved appearance at launch and whenever it changes. On iPhone and iPad it is
/// set on the view's window, so sheets, alerts and menus follow; CarPlay is left alone.
struct AppearanceApplier: ViewModifier {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    func body(content: Content) -> some View {
        #if os(iOS)
        content.background(WindowStyleSetter(style: appearance.interfaceStyle))
        #else
        content
            .onAppear { appearance.apply() }
            .onChange(of: appearance) { _, value in value.apply() }
        #endif
    }
}

#if os(iOS)
/// Sets `overrideUserInterfaceStyle` on the window it is placed in, as soon as it joins one.
private struct WindowStyleSetter: UIViewRepresentable {
    var style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StyleView {
        let view = StyleView()
        view.isUserInteractionEnabled = false
        view.style = style
        return view
    }

    func updateUIView(_ view: StyleView, context: Context) {
        view.style = style
    }

    final class StyleView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}
#endif

#if os(iOS)
/// A tall segmented switch for System, Light and Dark (the system segmented control
/// can't be made taller). System is the default.
private struct AppearanceSwitch: View {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppAppearance.allCases) { option in
                Button {
                    withAnimation(.snappy(duration: 0.25)) { appearance = option }
                } label: {
                    Text(option.title)
                        .font(.subheadline.weight(appearance == option ? .semibold : .regular))
                        .foregroundStyle(appearance == option ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            if appearance == option {
                                Capsule()
                                    .fill(Color(uiColor: .systemBackground))
                                    .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "selected", in: selection)
                            }
                        }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(appearance == option ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(Color(uiColor: .tertiarySystemFill))
        )
    }
}
#endif

/// A picker for the app's appearance (System, Light, Dark).
struct AppearancePicker: View {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    var body: some View {
        Picker(selection: $appearance) {
            ForEach(AppAppearance.allCases) { option in
                Text(option.title).tag(option)
            }
        } label: {
            Label("Appearance", systemImage: "circle.lefthalf.filled")
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedSidebarID: String?
    @State private var focusedTrackID: UUID?
    @State private var query = ""
    @State private var searchPresented = false
    @State private var selectedSearchIndex = 0
    @State private var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: "MusicPlayer.RecentSearches") ?? []
    #if os(macOS)
    @StateObject private var searchKeys = LibrarySearchKeys()
    #endif
    @State private var didOpenRestoredFolder = false
    @State private var showPlayer = false
    @Environment(\.requestReview) private var requestReview
    @State private var showFolderPicker = false
    @State private var showResetConfirmation = false
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    #if os(iOS)
    @State private var sidebarBeforeSearch: String?
    @StateObject private var updates = UpdateChecker.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showWhatsNew = false
    @State private var showWiFiTransfer = false
    /// iPhone only: the selected bottom tab and the Library tab's pushed folders.
    @State private var selectedTab: AppTab = .library
    @State private var libraryPath: [String] = []
    @State private var keyboardVisible = false
    @State private var bottomBarHeight: CGFloat = 0
    #endif

    /// iPhone uses a bottom tab bar; iPad and Mac keep the split view.
    private var usesTabs: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var libraryIsEmpty: Bool {
        app.library.folders.isEmpty
            && app.library.tracks.isEmpty
            && app.mediaLibrary.tracks.isEmpty
            && !app.mediaLibrary.isEnabled
            && !app.library.isScanning
    }

    var body: some View {
        Group {
            if libraryIsEmpty {
                WelcomeView(
                    chooseFolder: chooseFolder,
                    openWiFiTransfer: {
                        #if os(iOS)
                        showWiFiTransfer = true
                        #endif
                    },
                    useOnDeviceLibrary: {
                        Task {
                            await app.mediaLibrary.requestAccessAndLoad()
                            if app.mediaLibrary.isEnabled {
                                selectedSidebarID = SidebarSpecial.onThisPhone.rawValue
                                #if os(iOS)
                                if !app.mediaLibrary.tracks.isEmpty {
                                    selectedTab = .onPhone
                                }
                                #endif
                            }
                        }
                    }
                )
            } else {
                mainContent
                    .onAppear {
                        guard !didOpenRestoredFolder else { return }
                        didOpenRestoredFolder = true
                        if let track = app.player.currentTrack {
                            showFolder(for: track)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .musicPlayerFocusSearch)) { _ in
                        focusSearch()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .musicPlayerShowNowPlaying)) { _ in
                        openPlayer()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .musicPlayerRevealTrack)) { note in
                        guard let id = note.object as? UUID,
                              let track = app.allTracks.first(where: { $0.id == id }) else { return }
                        showFolder(for: track)
                    }
            }
        }
        .alert("Reset your library?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive, action: resetLibrary)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All folders and songs are removed from Cassette. Your music files are not deleted. You can add folders again at any time.")
        }
        .sheet(isPresented: $showPlayer) {
            NowPlayingView()
                .environmentObject(app)
                .modifier(PageSizedSheet())
        }
        // Back in the library after Now Playing: a calm moment to maybe ask for a rating.
        .onChange(of: showPlayer) { _, shown in
            if !shown { askForReviewIfAppropriate() }
        }
        #if os(iOS)
        .onChange(of: selectedTab) { old, new in
            if new == .library, old != .library { askForReviewIfAppropriate() }
        }
        .onChange(of: libraryPath) { old, new in
            if new.count < old.count { askForReviewIfAppropriate() }
        }
        .background {
            FolderPickerPresenter(isPresented: $showFolderPicker) { urls in
                app.library.add(urls: urls)
            }
        }
        .onOpenURL { url in
            // Songs, or a ZIP album (a Bandcamp download, say), from Files, Safari or the share sheet.
            app.library.importAudioFiles([url])
        }
        .sheet(isPresented: $showWiFiTransfer) {
            NavigationStack {
                WiFiTransferView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showWiFiTransfer = false }
                        }
                    }
            }
            .environmentObject(app)
        }
        .overlay(alignment: .top) {
            if let progress = app.library.importProgress {
                ImportProgressBanner(progress: progress, message: app.library.statusMessage)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: app.library.importProgress == nil)
        // App Store update check: at most once a day, on launch and when coming back to the app.
        .task {
            // What's New first, once per updated version; the update alert waits for it.
            if WhatsNew.shouldShow(existingUser: WhatsNew.hasEarlierUse(app)) {
                showWhatsNew = true
            }
            await updates.check()
        }
        .onChange(of: scenePhase) { old, phase in
            guard phase == .active else { return }
            // Coming back usually passes through .inactive, so count on every activation (once per day).
            ReviewPrompt.recordActiveDay()
            guard old == .background else { return }
            Task { await updates.check() }
        }
        .sheet(isPresented: $showWhatsNew, onDismiss: { WhatsNew.markSeen() }) {
            WhatsNewView(features: WhatsNew.currentFeatures) {
                showWhatsNew = false
            }
        }
        .alert("Update available", isPresented: updatePromptBinding) {
            Button("Update") { updates.openAppStore() }
            Button("Not Now", role: .cancel) { updates.skipAvailableVersion() }
        } message: {
            if let version = updates.availableVersion {
                Text("Cassette \(version) is on the App Store. You have \(updates.currentVersion).")
            }
        }
        #endif
    }

    #if os(iOS)
    /// The update alert, held back while the What's New sheet is on screen.
    private var updatePromptBinding: Binding<Bool> {
        Binding(
            get: { updates.showsPrompt && !showWhatsNew },
            set: { updates.showsPrompt = $0 }
        )
    }
    #endif

    private var libraryShell: some View {
        VStack(spacing: 0) {
            folderBrowser
            if app.player.currentTrack != nil {
                #if os(iOS)
                MiniPlayer(showPlayer: $showPlayer, onSearch: focusSearch, onOpenPlayer: { showPlayer = true }, onBack: goBackToFolders, canGoBack: canGoBackToFolders)
                #else
                MiniPlayer(showPlayer: $showPlayer, onSearch: focusSearch)
                #endif
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    @ViewBuilder
    private var mainContent: some View {
        #if os(iOS)
        if usesTabs {
            phoneTabs
        } else {
            libraryShell
        }
        #else
        libraryShell
        #endif
    }

    #if os(iOS)
    private var phoneTabs: some View {
        TabView(selection: $selectedTab) {
            // First tab: the full player, once a song is loaded.
            if hasCurrentTrack {
                NowPlayingView(showsCloseButton: false)
                    .padding(.bottom, keyboardVisible ? 0 : bottomBarHeight)
                    .modifier(AboveBottomBar(height: keyboardVisible ? 0 : bottomBarHeight))
                    .tabItem { Label("Now Playing", systemImage: "play.circle") }
                    .tag(AppTab.nowPlaying)
            }

            NavigationStack(path: $libraryPath) {
                libraryTabRoot
            }
            .modifier(AboveBottomBar(height: keyboardVisible ? 0 : bottomBarHeight))
            .tabItem { Label("Library", systemImage: "folder") }
            .tag(AppTab.library)

            NavigationStack {
                FavoritesList(focusTrackID: focusedTrackID)
            }
            .modifier(AboveBottomBar(height: keyboardVisible ? 0 : bottomBarHeight))
            .tabItem { Label("Favorites", systemImage: "heart") }
            .tag(AppTab.favorites)

            // Shown only once songs from the Music app have been added
            // (Settings › Use Songs on This iPhone asks for access).
            if hasOnPhoneSongs {
                NavigationStack {
                    MediaLibraryList(focusTrackID: focusedTrackID)
                }
                .modifier(AboveBottomBar(height: keyboardVisible ? 0 : bottomBarHeight))
                .tabItem { Label("On iPhone", systemImage: "iphone") }
                .tag(AppTab.onPhone)
            }

            NavigationStack {
                SettingsView(
                    updates: updates,
                    chooseFolder: chooseFolder,
                    showReset: { showResetConfirmation = true },
                    showWhatsNew: { showWhatsNew = true }
                )
            }
            .modifier(AboveBottomBar(height: keyboardVisible ? 0 : bottomBarHeight))
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(AppTab.settings)
        }
        .overlay(alignment: .bottom) {
            if !keyboardVisible {
                PhoneBottomBar(
                    selection: $selectedTab,
                    tabs: visibleTabs,
                    onSearch: focusSearch
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: keyboardVisible)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .onChange(of: hasOnPhoneSongs) { _, has in
            if !has, selectedTab == .onPhone {
                selectedTab = .library
            }
        }
        .onChange(of: hasCurrentTrack) { _, has in
            if !has, selectedTab == .nowPlaying {
                selectedTab = .library
            }
        }
    }

    private var hasOnPhoneSongs: Bool {
        !app.mediaLibrary.tracks.isEmpty
    }

    private var hasCurrentTrack: Bool {
        app.player.currentTrack != nil
    }

    /// The tabs in the bottom bar, in order; Now Playing and On iPhone only when they have content.
    private var visibleTabs: [AppTab] {
        var tabs: [AppTab] = []
        if hasCurrentTrack { tabs.append(.nowPlaying) }
        tabs += [.library, .favorites]
        if hasOnPhoneSongs { tabs.append(.onPhone) }
        tabs.append(.settings)
        return tabs
    }
    #endif

    /// iPhone: switch to the Now Playing tab. iPad and Mac: open the player sheet.
    private func openPlayer() {
        #if os(iOS)
        if usesTabs {
            if hasCurrentTrack {
                selectedTab = .nowPlaying
            }
            return
        }
        #endif
        showPlayer = true
    }

    #if os(iOS)

    /// The Library tab's first screen: every folder with songs; tap one to see its songs.
    private var libraryTabRoot: some View {
        List {
            if sidebarFolders.isEmpty {
                ContentUnavailableView {
                    Label("No folders yet", systemImage: "folder")
                } description: {
                    Text(app.library.isScanning ? app.library.statusMessage : "Add a folder of music to see it here.")
                } actions: {
                    Button("Add Folder", action: chooseFolder)
                }
            } else {
                ForEach(sidebarFolders) { item in
                    NavigationLink(value: item.id) {
                        sidebarFolderRow(item)
                    }
                }
            }
            if app.library.isScanning, !app.library.statusMessage.isEmpty, !sidebarFolders.isEmpty {
                Text(app.library.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: chooseFolder) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Folder")
            }
        }
        .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums")
        .searchSuggestions {
            searchSuggestionItems
        }
        .onSubmit(of: .search) { rememberSearch() }
        .navigationDestination(for: String.self) { id in
            if let item = sidebarFolders.first(where: { $0.id == id }) {
                FolderContents(folder: item.libraryFolder, relativePath: item.path, query: "", focusTrackID: focusedTrackID, songsOnly: true) { _ in }
            } else {
                ContentUnavailableView("Folder not found", systemImage: "folder")
            }
        }
    }

    @ViewBuilder
    private var searchSuggestionItems: some View {
        if !isSearching {
            // Before typing: searches made lately.
            if !recentSearches.isEmpty {
                Section("Recent Searches") {
                    ForEach(recentSearches, id: \.self) { text in
                        Button {
                            query = text
                        } label: {
                            Label {
                                Text(text).foregroundStyle(Color.primary)
                            } icon: {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                    Button("Clear Recent Searches", role: .destructive) {
                        recentSearches = []
                        UserDefaults.standard.removeObject(forKey: Self.recentSearchesKey)
                    }
                }
            }
        } else if isSearching && matchingSongs.isEmpty {
            Text("No track found")
                .foregroundStyle(.secondary)
        } else if isSearching {
            ForEach(matchingSongs) { track in
                Button {
                    playFromSearch(track)
                } label: {
                    Text(highlighted(track.title))
                        .foregroundStyle(Color.primary)
                }
                .tint(.primary)
            }
        }
    }
    #endif

    private var folderBrowser: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $selectedSidebarID) {
                Section {
                    // Shown once at least one song has been marked with the heart.
                    if !app.favoriteTracks.isEmpty {
                        sidebarSpecialRow(
                            id: SidebarSpecial.favorites.rawValue,
                            title: "Favorites",
                            systemImage: "heart.fill",
                            count: app.favoriteTracks.count
                        )
                    }
                    #if os(iOS)
                    // Shown only once songs from the Music app have been added
                    // ("Use Songs on This iPhone" below asks for access).
                    if !app.mediaLibrary.tracks.isEmpty {
                        sidebarSpecialRow(
                            id: SidebarSpecial.onThisPhone.rawValue,
                            title: "On This iPhone",
                            systemImage: "iphone",
                            count: app.mediaLibrary.tracks.count
                        )
                    }
                    #endif
                }
                ForEach(sidebarFolders) { item in
                    sidebarFolderRow(item)
                        .tag(item.id as String?)
                }
                Section {
                    Button(action: chooseFolder) {
                        Label("Add Folder", systemImage: "folder.badge.plus")
                    }
                    #if os(iOS)
                    Button {
                        showWiFiTransfer = true
                    } label: {
                        Label("Wi-Fi Transfer", systemImage: "wifi")
                    }
                    Button {
                        Task { await app.mediaLibrary.requestAccessAndLoad() }
                    } label: {
                        Label(
                            app.mediaLibrary.isEnabled ? "Refresh On This iPhone" : "Use Songs on This iPhone",
                            systemImage: "music.note.house"
                        )
                    }
                    #endif
                    Button {
                        app.library.rescanAll()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(app.library.isScanning)
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise.circle")
                    }
                    AppearancePicker()
                        .pickerStyle(.menu)
                    #if os(iOS)
                    if let version = updates.availableVersion {
                        Button {
                            updates.openAppStore()
                        } label: {
                            Label("Update to \(version)", systemImage: "arrow.down.circle")
                        }
                    }
                    #endif
                    if !app.library.statusMessage.isEmpty {
                        Text(app.library.statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    #if os(iOS)
                    if !app.mediaLibrary.statusMessage.isEmpty {
                        Text(app.mediaLibrary.statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }
            }
            .navigationTitle("Library")
            #if os(iOS)
            .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums")
            .searchSuggestions {
                searchSuggestionItems
            }
            .onSubmit(of: .search) { rememberSearch() }
            .onChange(of: searchPresented) { _, presented in
                guard !presented, let previous = sidebarBeforeSearch else { return }
                sidebarBeforeSearch = nil
                selectedSidebarID = previous
            }
            #else
            .searchable(text: $query, isPresented: $searchPresented, placement: .toolbar, prompt: "Songs, artists, albums")
            #endif
            .onChange(of: query) { _, _ in
                selectedSearchIndex = 0
            }
            #if os(macOS)
            .onChange(of: isSearching) { _, searching in
                if searching {
                    searchKeys.start()
                } else {
                    searchKeys.stop()
                }
            }
            .onDisappear {
                searchKeys.stop()
            }
            .background {
                LibrarySearchKeySync(keys: searchKeys, results: matchingSongs, index: $selectedSearchIndex, play: playFromSearch)
                SearchResultsDropdown(
                    isSearching: isSearching,
                    selection: selectedSearchIndex,
                    resultCount: matchingSongs.count,
                    panel: AnyView(searchResultPanel)
                )
            }
            #endif
        } detail: {
            NavigationStack {
                if selectedSidebarID == SidebarSpecial.favorites.rawValue {
                    FavoritesList(focusTrackID: focusedTrackID)
                } else if selectedSidebarID == SidebarSpecial.onThisPhone.rawValue {
                    MediaLibraryList(focusTrackID: focusedTrackID)
                } else if let item = selectedSidebarFolder {
                    FolderContents(folder: item.libraryFolder, relativePath: item.path, query: "", focusTrackID: focusedTrackID, songsOnly: true) { _ in }
                } else {
                    ContentUnavailableView("Choose a folder", systemImage: "folder", description: Text("Folders in your library appear on the left."))
                }
            }
        }
        #if os(macOS)
        .toolbarBackground(.visible, for: .windowToolbar)
        #endif
    }

    private func resetLibrary() {
        app.resetLibrary()
        selectedSidebarID = nil
        focusedTrackID = nil
        query = ""
        searchPresented = false
        #if os(iOS)
        libraryPath = []
        selectedTab = .library
        #endif
    }

    private static let recentSearchesKey = "MusicPlayer.RecentSearches"

    /// Keeps what was typed when a result is played, newest first, up to 8.
    private func rememberSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recentSearches = Array(list.prefix(8))
        UserDefaults.standard.set(recentSearches, forKey: Self.recentSearchesKey)
    }

    private func playFromSearch(_ track: Track) {
        rememberSearch()
        #if os(iOS)
        sidebarBeforeSearch = nil
        #endif
        app.playSongInItsFolder(track)
        query = ""
        searchPresented = false
        showFolder(for: track)
        #if os(iOS)
        // iPhone: go straight to the full player; the song's folder waits under Library.
        if usesTabs {
            selectedTab = .nowPlaying
        }
        #endif
    }

    private func showFolder(for track: Track) {
        focusedTrackID = track.id
        #if os(iOS)
        if usesTabs {
            if track.isMediaLibraryItem {
                selectedTab = .onPhone
                return
            }
            if app.favorites.contains(track), selectedTab == .favorites {
                return
            }
            let parent = (track.relativePath as NSString).deletingLastPathComponent
            selectedTab = .library
            libraryPath = [SidebarFolder.id(folderID: track.folderID, path: parent)]
            return
        }
        #endif
        if track.isMediaLibraryItem {
            selectedSidebarID = SidebarSpecial.onThisPhone.rawValue
            return
        }
        if app.favorites.contains(track), selectedSidebarID == SidebarSpecial.favorites.rawValue {
            return
        }
        let parent = (track.relativePath as NSString).deletingLastPathComponent
        selectedSidebarID = SidebarFolder.id(folderID: track.folderID, path: parent)
    }

    private var sidebarFolders: [SidebarFolder] {
        var items: [SidebarFolder] = []
        for libraryFolder in app.library.folders {
            let paths = Set(app.library.tracks.filter { $0.folderID == libraryFolder.id }.map {
                ($0.relativePath as NSString).deletingLastPathComponent
            })
            for path in paths {
                let name = path.isEmpty ? libraryFolder.name : (path as NSString).lastPathComponent
                items.append(SidebarFolder(libraryFolder: libraryFolder, path: path, name: name))
            }
        }
        let counts = Dictionary(grouping: items, by: \.name).mapValues(\.count)
        return items
            .map { item in
                var item = item
                    if counts[item.name, default: 0] > 1, !item.path.isEmpty {
                    let parent = (item.path as NSString).deletingLastPathComponent
                    let parentName = parent.isEmpty
                        ? item.libraryFolder.name
                        : (parent as NSString).lastPathComponent
                    if !parentName.isEmpty {
                        item.name = "\(parentName) / \(item.name)"
                    }
                }
                return item
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedSidebarFolder: SidebarFolder? {
        sidebarFolders.first { $0.id == selectedSidebarID }
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var matchingSongs: [Track] {
        Array(LibrarySearch.ranked(app.allTracks, query: query) { [$0.title, $0.artist, $0.album] }.prefix(10))
    }

    /// The title with each part that matches the search typed in bold on a light highlight,
    /// ignoring case and accents. Matches the whole phrase first, then each word on its own.
    private func highlighted(_ title: String) -> AttributedString {
        var text = AttributedString(title)
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return text }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let terms = text.range(of: phrase, options: options) != nil
            ? [phrase]
            : phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        for term in terms {
            var start = text.startIndex
            while start < text.endIndex, let range = text[start...].range(of: term, options: options) {
                text[range].inlinePresentationIntent = .stronglyEmphasized
                text[range].backgroundColor = Color.yellow.opacity(0.35)
                start = range.upperBound
            }
        }
        return text
    }

    private var searchResultPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            if matchingSongs.isEmpty {
                Text("No track found")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(matchingSongs.enumerated()), id: \.element.id) { index, track in
                    Button {
                        selectedSearchIndex = index
                        playFromSearch(track)
                    } label: {
                        Text(highlighted(track.title))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(index == selectedSearchIndex ? Color.accentColor.opacity(0.22) : Color.clear)
                    )
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12))
        }
    }

    private func sidebarSpecialRow(id: String, title: String, systemImage: String, count: Int) -> some View {
        NavigationLink(value: id) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer(minLength: 8)
                Text("\(count)")
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        }
        .tag(id as String?)
    }

    private func sidebarFolderRow(_ item: SidebarFolder) -> some View {
        let count = app.library.tracks.filter {
            $0.folderID == item.libraryFolder.id && ($0.relativePath as NSString).deletingLastPathComponent == item.path
        }.count
        return HStack {
            Label(item.name, systemImage: "folder")
            Spacer(minLength: 8)
            Text("\(count)")
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    #if os(iOS)
    /// True when there is somewhere to go back to: a folder's songs or an open search.
    /// On iPad the sidebar can be hidden, so going back to show it is always allowed.
    private var canGoBackToFolders: Bool {
        sizeClass != .compact || selectedSidebarID != nil || searchPresented
    }

    /// Leaves the current folder (and any search) and shows the folder list.
    private func goBackToFolders() {
        query = ""
        sidebarBeforeSearch = nil
        searchPresented = false
        if sizeClass == .compact {
            selectedSidebarID = nil
        }
        columnVisibility = .all
    }
    #endif

    private func focusSearch() {
        #if os(iOS)
        if usesTabs {
            selectedTab = .library
            libraryPath = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                searchPresented = true
                activateSearchField()
            }
            return
        }
        if sizeClass == .compact {
            if sidebarBeforeSearch == nil {
                sidebarBeforeSearch = selectedSidebarID
            }
            selectedSidebarID = nil
        }
        columnVisibility = .all
        searchPresented = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            searchPresented = true
            activateSearchField()
        }
        #else
        searchPresented = true
        #endif
    }

    #if os(iOS)
    private func activateSearchField() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows {
            if let field = searchField(in: window) {
                field.becomeFirstResponder()
                return
            }
        }
    }

    private func searchField(in view: UIView) -> UISearchBar? {
        if let field = view as? UISearchBar { return field }
        for subview in view.subviews {
            if let field = searchField(in: subview) { return field }
        }
        return nil
    }
    #endif

    /// Asks StoreKit for the rating prompt when `ReviewPrompt` says the moment is right.
    private func askForReviewIfAppropriate() {
        guard ReviewPrompt.shouldAsk(isPlaying: app.player.isPlaying) else { return }
        Task { @MainActor in
            // Let the navigation finish first, and check again: playback may have started meanwhile.
            try? await Task.sleep(for: .seconds(1))
            guard ReviewPrompt.shouldAsk(isPlaying: app.player.isPlaying) else { return }
            ReviewPrompt.markAsked()
            requestReview()
        }
    }

    private func chooseFolder() {
        #if os(macOS)
        app.library.pickFolders()
        #else
        showFolderPicker = true
        #endif
    }
}

#if os(iOS)
private enum AppTab: Hashable {
    case nowPlaying, library, favorites, onPhone, settings

    var title: String {
        switch self {
        case .nowPlaying: return "Now Playing"
        case .library: return "Library"
        case .favorites: return "Favorites"
        case .onPhone: return "On iPhone"
        case .settings: return "Settings"
        }
    }

    func symbol(selected: Bool) -> String {
        switch self {
        case .nowPlaying: return selected ? "play.circle.fill" : "play.circle"
        case .library: return selected ? "folder.fill" : "folder"
        case .favorites: return selected ? "heart.fill" : "heart"
        case .onPhone: return "iphone"
        case .settings: return selected ? "gearshape.fill" : "gearshape"
        }
    }
}

/// Settings tab (iPhone): the folder and library actions that sit under the sidebar on iPad.
private struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var updates: UpdateChecker
    @State private var checkingForUpdates = false
    @State private var updateStatus: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsRateRow = false
    var chooseFolder: () -> Void
    var showReset: () -> Void
    var showWhatsNew: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(app.library.folders) { folder in
                    Label(folder.name, systemImage: "folder")
                }
                .onDelete { offsets in
                    let folders = offsets.map { app.library.folders[$0] }
                    folders.forEach(app.library.remove)
                }
                Button(action: chooseFolder) {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }
                NavigationLink {
                    WiFiTransferView()
                } label: {
                    Label("Wi-Fi Transfer", systemImage: "wifi")
                }
                Button {
                    app.library.rescanAll()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(app.library.isScanning || app.library.folders.isEmpty)
            } header: {
                Text("Music Folders")
            } footer: {
                if !app.library.statusMessage.isEmpty {
                    Text(app.library.statusMessage)
                } else if !app.library.folders.isEmpty {
                    Text("Swipe left on a folder to remove it from Cassette. Your files are not deleted.")
                }
            }

            Section {
                Button {
                    Task { await app.mediaLibrary.requestAccessAndLoad() }
                } label: {
                    Label(
                        app.mediaLibrary.isEnabled ? "Refresh On This iPhone" : "Use Songs on This iPhone",
                        systemImage: "music.note.house"
                    )
                }
            } header: {
                Text("Music App")
            } footer: {
                if !app.mediaLibrary.statusMessage.isEmpty {
                    Text(app.mediaLibrary.statusMessage)
                }
            }

            Section("Sound") {
                NavigationLink {
                    EqualizerView()
                } label: {
                    LabeledContent {
                        Text(app.player.eqPreset.title)
                    } label: {
                        Label("Equalizer", systemImage: "slider.vertical.3")
                    }
                }
            }

            Section {
                AppearanceSwitch()
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            } header: {
                Text("Appearance")
            }

            Section("Library") {
                Button(role: .destructive, action: showReset) {
                    Label("Reset Library", systemImage: "arrow.counterclockwise.circle")
                }
            }

            Section("About") {
                LabeledContent("Version", value: versionText)
                if showsRateRow {
                    Link(destination: UpdateChecker.writeReviewURL) {
                        Label("Rate Cassette", systemImage: "star")
                    }
                }
                if !WhatsNew.currentFeatures.isEmpty {
                    Button(action: showWhatsNew) {
                        Label("What\u{2019}s New", systemImage: "sparkles")
                    }
                }
                NavigationLink {
                    MoreAppsView()
                } label: {
                    Label("More from Mujassir", systemImage: "square.grid.2x2")
                }
                if let version = updates.availableVersion {
                    Button {
                        updates.openAppStore()
                    } label: {
                        Label("Update to \(version)", systemImage: "arrow.down.circle")
                    }
                } else {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        HStack {
                            Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if checkingForUpdates {
                                ProgressView()
                            } else if let updateStatus {
                                Text(updateStatus)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(checkingForUpdates)
                }
                if let url = URL(string: "https://mujassir.com/cassette/support") {
                    Link(destination: url) {
                        Label("Support & Feedback", systemImage: "questionmark.circle")
                    }
                }
                if let url = URL(string: "https://mujassir.com/cassette/privacy") {
                    Link(destination: url) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .onAppear { showsRateRow = ReviewPrompt.showsRateRow }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // Count today first (it only counts once), so the row is right if Settings was left open.
            ReviewPrompt.recordActiveDay()
            showsRateRow = ReviewPrompt.showsRateRow
        }
    }

    private func checkForUpdates() async {
        checkingForUpdates = true
        updateStatus = nil
        let result = await updates.checkForUpdate(force: true)
        checkingForUpdates = false
        switch result {
        case .upToDate: updateStatus = "Up to date"
        case .failed: updateStatus = "Couldn\u{2019}t check"
        case .updateAvailable, nil: updateStatus = nil
        }
    }

    private var versionText: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? WhatsNew.currentVersion : "\(WhatsNew.currentVersion) (\(build))"
    }
}

/// Shown over the app while a ZIP album is unpacked.
private struct ImportProgressBanner: View {
    let progress: Double
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
            ProgressView(value: progress)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}

/// Hides the system tab bar and keeps a tab's content clear of the custom bottom bar.
private struct AboveBottomBar: ViewModifier {
    var height: CGFloat

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .tabBar)
            // Every list and scroll view in the tab can scroll its last rows clear of the
            // bar, with a little breathing room above it.
            .contentMargins(.bottom, height > 0 ? height + 16 : 0, for: .scrollContent)
            .contentMargins(.bottom, height > 0 ? height : 0, for: .scrollIndicators)
    }
}

/// iPhone bottom bar: a search button, then the tab buttons in one glass panel. Now Playing is its own tab.
private struct PhoneBottomBar: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: AppTab
    var tabs: [AppTab]
    var onSearch: () -> Void
    @Namespace private var selectionPill

    var body: some View {
        HStack(spacing: 10) {
            // Search the whole library from any tab.
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 62, height: 62)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(BarGlass(cornerRadius: 31, shadowOpacity: colorScheme == .dark ? 0.5 : 0.12))
            .accessibilityLabel("Search")

            HStack(spacing: 0) {
                ForEach(tabs, id: \.self) { tab in
                    tabButton(tab)
                }
            }
            .padding(4)
            .modifier(BarGlass(cornerRadius: 31, shadowOpacity: colorScheme == .dark ? 0.5 : 0.12))
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 2)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: tabs)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = selection == tab
        return Button {
            withAnimation(.snappy(duration: 0.25)) { selection = tab }
        } label: {
            Image(systemName: tab.symbol(selected: selected))
                .font(.system(size: 22, weight: .medium))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                        .matchedGeometryEffect(id: "pill", in: selectionPill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Liquid Glass on iOS 26, like system bars; a material panel before that.
private struct BarGlass: ViewModifier {
    var cornerRadius: CGFloat
    var shadowOpacity: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background {
                shape
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(shadowOpacity), radius: 12, y: 4)
            }
        }
    }
}

#endif

private enum SidebarSpecial: String {
    case favorites = "__favorites__"
    case onThisPhone = "__on_this_phone__"
}

private struct SidebarFolder: Identifiable, Hashable {
    var libraryFolder: MusicFolder
    var path: String
    var name: String

    var id: String { Self.id(folderID: libraryFolder.id, path: path) }

    static func id(folderID: UUID, path: String) -> String {
        folderID.uuidString + "\n" + path
    }
}

private struct WelcomeView: View {
    @EnvironmentObject private var app: AppModel
    var chooseFolder: () -> Void
    var openWiFiTransfer: () -> Void
    var useOnDeviceLibrary: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "music.note.list")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Your music, privately")
                .font(.title2.bold())
            Text("Cassette plays files you own and songs already on this \(deviceName). Nothing is uploaded.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            VStack(spacing: 12) {
                Button("Choose Music Folder", action: chooseFolder)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                #if os(iOS)
                Button("Use Songs on This iPhone", action: useOnDeviceLibrary)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button(action: openWiFiTransfer) {
                    Label("Add from a Computer over Wi-Fi", systemImage: "wifi")
                }
                .font(.subheadline)
                if app.mediaLibrary.isLoading {
                    ProgressView("Checking music on this iPhone…")
                        .font(.footnote)
                }
                if !app.mediaLibrary.statusMessage.isEmpty {
                    Text(app.mediaLibrary.statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                #endif
            }
            Text("Tip: Share or AirDrop audio or a ZIP album into Cassette, or pick files from Downloads.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Text("MP3, M4A, AAC, ALAC, FLAC, WAV, AIFF")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var deviceName: String {
        #if os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }
}

private struct FavoritesList: View {
    @EnvironmentObject private var app: AppModel
    var focusTrackID: UUID?

    var body: some View {
        let songs = app.favoriteTracks
        List {
            if songs.isEmpty {
                ContentUnavailableView(
                    "No favorites yet",
                    systemImage: "heart",
                    description: Text("Tap the heart on a song or in Now Playing.")
                )
            } else {
                ForEach(songs) { track in
                    TrackRow(track: track, tracks: songs) {
                        app.playFavorites(startingAt: track)
                    }
                    .id(track.id)
                }
            }
        }
        .navigationTitle("Favorites")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct MediaLibraryList: View {
    @EnvironmentObject private var app: AppModel
    var focusTrackID: UUID?

    var body: some View {
        let songs = app.mediaLibrary.tracks
        List {
            if !app.mediaLibrary.isEnabled && songs.isEmpty {
                ContentUnavailableView(
                    "Songs on this iPhone",
                    systemImage: "iphone",
                    description: Text(
                        app.mediaLibrary.statusMessage.isEmpty
                            ? "Allow access to play music already on your device."
                            : app.mediaLibrary.statusMessage
                    )
                )
                #if os(iOS)
                if app.mediaLibrary.authorization == .denied || app.mediaLibrary.authorization == .restricted {
                    Button("Open Settings") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                } else {
                    Button("Allow Media Library Access") {
                        Task { await app.mediaLibrary.requestAccessAndLoad() }
                    }
                }
                #else
                Button("Allow Media Library Access") {
                    Task { await app.mediaLibrary.requestAccessAndLoad() }
                }
                #endif
            } else if songs.isEmpty {
                ContentUnavailableView(
                    "No playable songs",
                    systemImage: "music.note",
                    description: Text(app.mediaLibrary.statusMessage.isEmpty
                        ? "Download songs to this iPhone, then refresh."
                        : app.mediaLibrary.statusMessage)
                )
            } else {
                ForEach(songs) { track in
                    TrackRow(track: track, tracks: songs)
                        .id(track.id)
                }
            }
        }
        .navigationTitle("On This iPhone")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await app.mediaLibrary.requestAccessAndLoad() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh")
            }
        }
    }
}

private struct FolderContents: View {
    @EnvironmentObject private var app: AppModel
    var folder: MusicFolder
    var relativePath: String
    var query: String
    var focusTrackID: UUID?
    var songsOnly = false
    var open: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if (!songsOnly && childFolders.isEmpty && directTracks.isEmpty) || (songsOnly && directTracks.isEmpty) {
                    ContentUnavailableView(
                        "Nothing here",
                        systemImage: "folder",
                        description: Text(app.library.isScanning ? app.library.statusMessage : "This folder has no audio files.")
                    )
                } else {
                    if !songsOnly && !childFolders.isEmpty {
                        Section("Folders") {
                            ForEach(childFolders) { child in
                                Button {
                                    open(child.path)
                                } label: {
                                    HStack {
                                        Label(child.name, systemImage: "folder")
                                            .foregroundStyle(.primary)
                                        Spacer(minLength: 8)
                                        Text("\(trackCount(under: child.path))")
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !directTracks.isEmpty {
                        Section("Songs") {
                            ForEach(directTracks) { track in
                                TrackRow(track: track, tracks: directTracks)
                                    .id(track.id)
                            }
                        }
                    }
                }
            }
            .onAppear {
                scrollToFocusedTrack(with: proxy)
            }
            .onChange(of: focusTrackID) { _, _ in
                scrollToFocusedTrack(with: proxy)
            }
        }
        .navigationTitle(songsOnly ? songListTitle : breadcrumb)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    app.songSortOrder = app.songSortOrder.toggled
                } label: {
                    Image(systemName: app.songSortOrder.symbol)
                }
                .accessibilityLabel(app.songSortOrder.label)
                Menu {
                    ForEach(SongSort.allCases) { option in
                        Button {
                            app.songSort = option
                        } label: {
                            if app.songSort == option {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .accessibilityLabel("Sort by \(app.songSort.title)")
            }
        }
    }

    private func scrollToFocusedTrack(with proxy: ScrollViewProxy) {
        guard let focusTrackID, directTracks.contains(where: { $0.id == focusTrackID }) else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(focusTrackID, anchor: .center)
        }
    }

    private var songListTitle: String {
        relativePath.isEmpty ? folder.name : (relativePath as NSString).lastPathComponent
    }

    private var breadcrumb: String {
        var parts = [folder.name]
        if !relativePath.isEmpty {
            parts.append(contentsOf: relativePath.split(separator: "/").map(String.init))
        }
        return parts.joined(separator: " › ")
    }

    private var folderTracks: [Track] {
        app.library.tracks.filter { $0.folderID == folder.id }
    }

    private var childFolders: [FolderGroup] {
        let prefix = relativePath.isEmpty ? "" : relativePath + "/"
        var names = Set<String>()
        for track in folderTracks {
            let parent = (track.relativePath as NSString).deletingLastPathComponent
            guard parent.hasPrefix(prefix) else { continue }
            let rest = String(parent.dropFirst(prefix.count))
            guard let name = rest.split(separator: "/").first else { continue }
            names.insert(String(name))
        }
        let groups = names.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }.map { name in
            FolderGroup(path: relativePath.isEmpty ? name : prefix + name)
        }
        return LibrarySearch.ranked(groups, query: query) { group in
            [group.name] + tracks(under: group.path).flatMap { [$0.title, $0.artist, $0.album] }
        }
    }

    private var directTracks: [Track] {
        let songs = folderTracks
            .filter { ($0.relativePath as NSString).deletingLastPathComponent == relativePath }
        let ordered = sortedSongs(songs, by: app.songSort, order: app.songSortOrder)
        return LibrarySearch.ranked(ordered, query: query) { [$0.title, $0.artist, $0.album] }
    }

    private func tracks(under path: String) -> [Track] {
        let prefix = path.isEmpty ? "" : path + "/"
        return folderTracks.filter { track in
            let parent = (track.relativePath as NSString).deletingLastPathComponent
            return parent == path || parent.hasPrefix(prefix)
        }
    }

    private func trackCount(under path: String) -> Int {
        tracks(under: path).count
    }
}

private struct TrackRow: View {
    @EnvironmentObject private var app: AppModel
    var track: Track
    var tracks: [Track]
    var onPlay: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let onPlay {
                    onPlay()
                } else {
                    app.player.play(tracks: tracks, startingAt: track)
                }
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(track: track, side: 44)
                    ContinuingTitle(
                        title: track.title,
                        primary: isCurrent ? Color.accentColor : Color.primary
                    )
                    Spacer(minLength: 8)
                    Text(formatTime(track.duration))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                app.toggleFavorite(track)
            } label: {
                Image(systemName: app.favorites.contains(track) ? "heart.fill" : "heart")
                    .foregroundStyle(app.favorites.contains(track) ? Color.red : Color.secondary)
                    .frame(width: 36, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(app.favorites.contains(track) ? "Remove from Favorites" : "Add to Favorites")
        }
    }

    private var isCurrent: Bool {
        app.player.currentTrack?.id == track.id
    }
}

private struct ContinuingTitle: View {
    var title: String
    var primary: Color
    @State private var width: CGFloat = 0

    var body: some View {
        let lines = TitleSplit.lines(title, width: width)
        VStack(alignment: .leading, spacing: 2) {
            Text(lines.head)
                .foregroundStyle(primary)
                .lineLimit(1)
            if !lines.tail.isEmpty {
                Text(lines.tail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: TitleWidthKey.self, value: geo.size.width)
            }
        }
        .onPreferenceChange(TitleWidthKey.self) { newWidth in
            if abs(newWidth - width) > 0.5 {
                width = newWidth
            }
        }
    }
}

private struct TitleWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private enum TitleSplit {
    static func lines(_ title: String, width: CGFloat) -> (head: String, tail: String) {
        guard width > 8 else { return (title, "") }
        let font = bodyFont()
        if textWidth(title, font: font) <= width {
            return (title, "")
        }
        let characters = Array(title)
        var low = 1
        var high = characters.count
        var fit = 1
        while low <= high {
            let mid = (low + high) / 2
            let prefix = String(characters.prefix(mid))
            if textWidth(prefix, font: font) <= width {
                fit = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        if fit < characters.count {
            let slice = characters[..<fit]
            if let space = slice.lastIndex(of: " "), space > fit / 3 {
                fit = space
            }
        }
        let head = String(characters.prefix(fit)).trimmingCharacters(in: .whitespaces)
        let tail = String(characters.dropFirst(fit)).trimmingCharacters(in: .whitespaces)
        return (head, tail)
    }

    #if os(iOS)
    private static func bodyFont() -> UIFont {
        UIFont.preferredFont(forTextStyle: .body)
    }

    private static func textWidth(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
    #else
    private static func bodyFont() -> NSFont {
        NSFont.preferredFont(forTextStyle: .body)
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
    #endif
}

struct MiniPlayer: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var showPlayer: Bool
    var onSearch: () -> Void
    var onOpenPlayer: (() -> Void)? = nil
    var reservesHomeArea = true
    var usesSystemIcons = false
    var onShowFolder: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil
    var canGoBack = false

    /// Space between the bar's contents and the screen edges, so the seek bar and
    /// buttons clear the phone's rounded corners.
    private var edgeInset: CGFloat {
        #if os(iOS)
        reservesHomeArea ? 16 : 8
        #else
        8
        #endif
    }

    private var cardColor: Color {
        colorScheme == .dark ? Color(white: 0.15) : Color(white: 0.90)
    }

    var body: some View {
        if let track = app.player.currentTrack {
            VStack(spacing: 8) {
                Group {
                    if usesSystemIcons {
                        TickerTitle(text: track.title, running: app.player.isPlaying)
                    } else {
                        #if os(iOS)
                        TickerTitle(text: track.title, running: app.player.isPlaying, font: .headline, lineHeight: 26)
                        #else
                        Text(track.title)
                            .font(.headline)
                            .lineLimit(1)
                        #endif
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, edgeInset + 8)
                .padding(.top, 14)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenPlayer?()
                }
                SeekBar(barHeight: 36)
                    .padding(.horizontal, edgeInset)
                HStack(spacing: usesSystemIcons ? 0 : 20) {
                    if usesSystemIcons {
                        barButton("magnifyingglass", label: "Search", expands: true) {
                            onSearch()
                        }
                    }
                    #if os(iOS)
                    if !usesSystemIcons {
                        barButton("chevron.backward", label: "Back to folders", expands: false) {
                            onBack?()
                        }
                        .disabled(!canGoBack)
                        .opacity(canGoBack ? 1 : 0.35)
                    }
                    #endif
                    barButton("backward.fill", label: "Previous", expands: usesSystemIcons) {
                        app.player.previous()
                    }
                    Button {
                        app.player.toggle()
                    } label: {
                        Image(systemName: app.player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: usesSystemIcons ? 48 : 44))
                            .frame(maxWidth: usesSystemIcons ? .infinity : nil, minHeight: 52)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(app.player.isPlaying ? "Pause" : "Play")
                    barButton("forward.fill", label: "Next", expands: usesSystemIcons) {
                        app.player.next()
                    }
                    #if os(iOS)
                    if !usesSystemIcons {
                        barButton("magnifyingglass", label: "Search", expands: false) {
                            onSearch()
                        }
                    }
                    #endif
                    if usesSystemIcons {
                        barButton("folder", label: "Folder", expands: true) {
                            onShowFolder?()
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, edgeInset)
                .padding(.bottom, 12)
            }
            .modifier(HomeAreaPadding(enabled: reservesHomeArea))
            .background {
                if reservesHomeArea {
                    Rectangle()
                        .fill(cardColor)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .padding(.horizontal, reservesHomeArea ? 0 : 10)
            .padding(.top, reservesHomeArea ? 0 : 10)
            .padding(.bottom, reservesHomeArea ? 0 : 10)
        }
    }

    private func barButton(_ symbol: String, label: String, active: Bool = false, expands: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(maxWidth: expands ? .infinity : nil, minHeight: 52)
                .frame(minWidth: expands ? nil : 52)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

private struct TickerTitle: View {
    var text: String
    var running: Bool
    var font: Font = .system(size: 15)
    var lineHeight: CGFloat = 22
    @State private var offset: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var timer: Timer?

    var body: some View {
        GeometryReader { geo in
            let scrolls = textWidth > geo.size.width
            HStack(spacing: spacing) {
                title
                if scrolls {
                    title
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: scrolls ? offset : 0)
            .frame(maxHeight: .infinity, alignment: .leading)
            .onAppear {
                containerWidth = geo.size.width
                syncTimer()
            }
            .onChange(of: geo.size.width) { _, width in
                containerWidth = width
                syncTimer()
            }
            .onChange(of: text) { _, _ in
                offset = 0
            }
            .onChange(of: textWidth) { _, _ in
                syncTimer()
            }
            .onChange(of: running) { _, _ in
                syncTimer()
            }
            .onDisappear { stopTimer() }
        }
        .frame(height: lineHeight)
        .clipped()
    }

    private var spacing: CGFloat { 40 }

    private var title: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .fixedSize()
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { textWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in
                            textWidth = width
                        }
                }
            }
    }

    private func syncTimer() {
        stopTimer()
        let travel = textWidth + spacing
        guard running, textWidth > containerWidth, travel > 0 else { return }
        let timer = Timer(timeInterval: 1.0 / 40, repeats: true) { _ in
            Task { @MainActor in
                offset -= 0.7
                if offset <= -travel {
                    offset += travel
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

private struct HomeAreaPadding: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.safeAreaPadding(.bottom)
        } else {
            content
        }
    }
}

/// On iPad the default form sheet is too short for Now Playing and clips the
/// controls; the page size gives it the room it needs. iPhone is unaffected.
private struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showEqualizer = false
    /// False when shown as the iPhone Now Playing tab rather than a sheet.
    var showsCloseButton = true

    private let audiobookRates: [Float] = [0.8, 1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                topBar
                if let track = app.player.currentTrack {
                    Spacer(minLength: 8)
                    artwork(track, in: geo.size)
                    Spacer(minLength: 16)
                    titleRow(track)
                    optionsRow
                        .padding(.top, 14)
                    Spacer(minLength: 12)
                    seekSection
                    transport
                        .padding(.top, 6)
                } else {
                    Spacer()
                    ContentUnavailableView("Nothing playing", systemImage: "music.note")
                    Spacer()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background { ArtworkBackdrop() }
        .sheet(isPresented: $showEqualizer) {
            NavigationStack {
                EqualizerView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showEqualizer = false }
                        }
                    }
            }
            .environmentObject(app)
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 520)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 720)
        #endif
    }

    // MARK: Parts

    private var topBar: some View {
        HStack {
            if showsCloseButton {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            Spacer()
            VStack(spacing: 1) {
                Text(app.player.listeningMode == .audiobook ? "Audiobook" : "Now Playing")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if let album = app.player.currentTrack?.album, !album.isEmpty {
                    Text(album)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
            }
            Spacer()
            // Balances the close button so the heading stays centred.
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.top, 8)
    }

    private func artwork(_ track: Track, in size: CGSize) -> some View {
        let side = max(min(size.width - 48, size.height * 0.42, 420), 120)
        return ArtworkView(track: track, side: side)
            .scaleEffect(app.player.isPlaying ? 1 : 0.86)
            .shadow(color: .black.opacity(app.player.isPlaying ? 0.35 : 0.18), radius: app.player.isPlaying ? 24 : 12, y: 10)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: app.player.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private func titleRow(_ track: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(track.artist)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                app.toggleFavorite(track)
            } label: {
                Image(systemName: app.favorites.contains(track) ? "heart.fill" : "heart")
                    .font(.title2)
                    .foregroundStyle(app.favorites.contains(track) ? Color.red : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(app.favorites.contains(track) ? "Remove from Favorites" : "Add to Favorites")
        }
    }

    private var seekSection: some View {
        VStack(spacing: 2) {
            SeekBar(barHeight: 28, trackColor: Color.primary.opacity(0.15))
            HStack {
                Text(formatTime(app.player.currentTime))
                Spacer()
                Text("-" + formatTime(max(app.player.duration - app.player.currentTime, 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack {
            if app.player.listeningMode == .music {
                control("shuffle", active: app.player.shuffle, size: 20, label: "Shuffle") {
                    app.player.toggleShuffle()
                }
            } else {
                control("gobackward.15", size: 24, label: "Skip back 15 seconds") {
                    app.player.skipBackward()
                }
            }
            Spacer()
            control("backward.fill", size: 32, label: app.player.listeningMode == .audiobook ? "Previous chapter" : "Previous") {
                app.player.previous()
            }
            Spacer()
            Button {
                app.player.toggle()
            } label: {
                Image(systemName: app.player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 72))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(app.player.isPlaying ? "Pause" : "Play")
            Spacer()
            control("forward.fill", size: 32, label: app.player.listeningMode == .audiobook ? "Next chapter" : "Next") {
                app.player.next()
            }
            Spacer()
            if app.player.listeningMode == .music {
                control(app.player.repeatMode.symbol, active: app.player.repeatMode != .off, size: 20, label: app.player.repeatMode.label) {
                    app.player.cycleRepeat()
                }
            } else {
                control("goforward.30", size: 24, label: "Skip forward 30 seconds") {
                    app.player.skipForward()
                }
            }
        }
    }

    /// Listening mode, speed (audiobooks, beside the mode), sleep timer, EQ (iPad and Mac) and AirPlay.
    private var optionsRow: some View {
        HStack(alignment: .top, spacing: 0) {
            Menu {
                Picker("Listening mode", selection: Binding(
                    get: { app.player.listeningMode },
                    set: { app.player.setListeningMode($0) }
                )) {
                    Label("Music", systemImage: "music.note").tag(ListeningMode.music)
                    Label("Audiobook", systemImage: "headphones").tag(ListeningMode.audiobook)
                }
            } label: {
                option(
                    app.player.listeningMode == .audiobook ? "headphones" : "music.note",
                    app.player.listeningMode.label
                )
            }

            if app.player.listeningMode == .audiobook {
                Menu {
                    Picker("Speed", selection: Binding(
                        get: { app.player.playbackRate },
                        set: { app.player.setPlaybackRate($0) }
                    )) {
                        ForEach(audiobookRates, id: \.self) { rate in
                            Text(rateLabel(rate)).tag(rate)
                        }
                    }
                } label: {
                    option("gauge.with.dots.needle.67percent", rateLabel(app.player.playbackRate), active: app.player.playbackRate != 1)
                }
            }

            Menu {
                ForEach([5, 15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        app.player.startSleepTimer(.minutes(minutes))
                    }
                }
                Button("End of track") {
                    app.player.startSleepTimer(.endOfTrack)
                }
                if app.player.sleepTimerActive {
                    Button("Cancel timer", role: .destructive) {
                        app.player.cancelSleepTimer()
                    }
                }
            } label: {
                if let remaining = app.player.sleepRemaining, app.player.sleepTimerActive {
                    option("moon.zzz.fill", formatTime(remaining), active: true)
                } else {
                    option("moon.zzz", "Sleep")
                }
            }

            // On iPhone the equalizer lives in Settings; iPad and Mac have no Settings tab.
            if !isPhone {
                Menu {
                    Picker("EQ", selection: Binding(
                        get: { app.player.eqPreset },
                        set: { app.player.eqPreset = $0 }
                    )) {
                        ForEach(EQPreset.presets + [.custom]) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    Divider()
                    Button {
                        showEqualizer = true
                    } label: {
                        Label("Edit Equalizer…", systemImage: "slider.vertical.3")
                    }
                } label: {
                    option("slider.horizontal.3", app.player.eqPreset == .off ? "EQ" : app.player.eqPreset.title, active: app.player.eqPreset != .off)
                }

            }

            #if os(iOS)
            VStack(spacing: 4) {
                RoutePicker()
                    .frame(width: 28, height: 28)
                Text("AirPlay")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            #endif
        }
        .tint(.primary)
    }

    private var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private func option(_ symbol: String, _ title: String, active: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(height: 28)
            Text(title)
                .font(.caption2)
                .lineLimit(1)
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func rateLabel(_ rate: Float) -> String {
        // %g keeps 1.25 and 1.75 exact and drops trailing zeros (1×, 0.8×, 2×).
        String(format: "%g×", rate)
    }

    private func control(_ symbol: String, active: Bool = false, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Presets and a 10-band manual equalizer. Moving a band switches to Custom.
struct EqualizerView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(EQPreset.presets + [.custom]) { preset in
                            Button {
                                withAnimation(.snappy) { app.player.eqPreset = preset }
                            } label: {
                                Text(preset.title)
                                    .font(.subheadline.weight(app.player.eqPreset == preset ? .semibold : .regular))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .foregroundStyle(app.player.eqPreset == preset ? Color.white : Color.primary)
                                    .background(
                                        Capsule().fill(app.player.eqPreset == preset ? Color.accentColor : Color.secondary.opacity(0.15))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(app.player.eqPreset == preset ? .isSelected : [])
                            .id(preset)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .onAppear { proxy.scrollTo(app.player.eqPreset, anchor: .center) }
                .onChange(of: app.player.eqPreset) { _, preset in
                    withAnimation { proxy.scrollTo(preset, anchor: .center) }
                }
                }

                EQBandsView(
                    gains: app.player.activeEQGains,
                    active: app.player.eqPreset != .off,
                    onChange: setGain
                )
                .frame(height: 300)
                .padding(.horizontal, 12)

                Text("Drag a bar up or down to boost or cut that range. Double-tap a bar to reset it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)

                if app.player.eqPreset != .off {
                    Button("Reset to Default") {
                        withAnimation(.snappy) {
                            app.player.customEQGains = Array(repeating: 0, count: Equalizer.frequencies.count)
                            app.player.eqPreset = .off
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle("Equalizer")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// Starts Custom from whatever is playing now, then changes one band.
    private func setGain(_ index: Int, _ gain: Float) {
        var gains = app.player.activeEQGains
        gains[index] = gain
        app.player.customEQGains = gains
        if app.player.eqPreset != .custom {
            app.player.eqPreset = .custom
        }
    }
}

/// Ten vertical bars with a response curve through them; drag anywhere in a column.
private struct EQBandsView: View {
    var gains: [Float]
    var active: Bool
    var onChange: (Int, Float) -> Void

    private let labelHeight: CGFloat = 20
    private let range = Equalizer.range

    var body: some View {
        GeometryReader { geo in
            let count = Equalizer.frequencies.count
            let column = geo.size.width / CGFloat(count)
            let top = labelHeight
            let height = geo.size.height - labelHeight * 2
            let y: (Float) -> CGFloat = { gain in
                top + height * CGFloat((range.upperBound - gain) / (range.upperBound - range.lowerBound))
            }
            let points = gains.indices.map { CGPoint(x: column * (CGFloat($0) + 0.5), y: y(gains[$0])) }

            ZStack(alignment: .topLeading) {
                // Grid: +12, +6, 0, -6, -12 dB.
                ForEach([12, 6, 0, -6, -12] as [Float], id: \.self) { level in
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y(level)))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y(level)))
                    }
                    .stroke(Color.secondary.opacity(level == 0 ? 0.45 : 0.18), style: StrokeStyle(lineWidth: 1, dash: level == 0 ? [] : [3, 4]))
                }

                // Tracks and the filled part from 0 dB to each band's gain.
                ForEach(gains.indices, id: \.self) { index in
                    let x = column * (CGFloat(index) + 0.5)
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                        .frame(width: 6, height: height)
                        .position(x: x, y: top + height / 2)
                    let zero = y(0)
                    let value = y(gains[index])
                    Capsule()
                        .fill(active ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.3))
                        .frame(width: 6, height: max(abs(value - zero), 0.1))
                        .position(x: x, y: (value + zero) / 2)
                }

                // Smooth response curve through every band (Catmull-Rom).
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for i in 1..<points.count {
                        let p0 = points[max(i - 2, 0)], p1 = points[i - 1]
                        let p2 = points[i], p3 = points[min(i + 1, points.count - 1)]
                        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                        path.addCurve(to: p2, control1: c1, control2: c2)
                    }
                }
                .stroke(active ? Color.accentColor : Color.secondary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

                // Thumbs, gain labels and frequency labels.
                ForEach(gains.indices, id: \.self) { index in
                    let x = column * (CGFloat(index) + 0.5)
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(active ? Color.accentColor : Color.secondary, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .frame(width: 22, height: 22)
                        .position(points[index])
                    Text(gainLabel(gains[index]))
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(gains[index] == 0 ? Color.secondary : Color.primary)
                        .position(x: x, y: labelHeight / 2)
                    Text(frequencyLabel(Equalizer.frequencies[index]))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .position(x: x, y: geo.size.height - labelHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let index = min(max(Int(value.startLocation.x / column), 0), count - 1)
                        let fraction = Float((value.location.y - top) / max(height, 1))
                        var gain = range.upperBound - fraction * (range.upperBound - range.lowerBound)
                        gain = min(max((gain * 2).rounded() / 2, range.lowerBound), range.upperBound)
                        if gain != gains[index] { onChange(index, gain) }
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in
                        let index = min(max(Int(value.location.x / column), 0), count - 1)
                        onChange(index, 0)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Equalizer bands")
            .accessibilityValue(zip(Equalizer.frequencies, gains).map { "\(frequencyLabel($0)) hertz \(gainLabel($1)) decibels" }.joined(separator: ", "))
        }
    }

    private func gainLabel(_ gain: Float) -> String {
        if gain == 0 { return "0" }
        let text = gain == gain.rounded() ? String(format: "%.0f", abs(gain)) : String(format: "%.1f", abs(gain))
        return (gain > 0 ? "+" : "−") + text
    }

    private func frequencyLabel(_ frequency: Float) -> String {
        frequency >= 1_000 ? String(format: "%.0fk", frequency / 1_000) : String(format: "%.0f", frequency)
    }
}

/// The current song's artwork, blurred behind Now Playing; plain background without artwork.
private struct ArtworkBackdrop: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        ZStack {
            #if os(iOS)
            Color(uiColor: .systemBackground)
            #else
            Color(nsColor: .windowBackgroundColor)
            #endif
            if let track = app.player.currentTrack, let image = app.player.artworkImage(for: track) {
                GeometryReader { geo in
                    platformImage(image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 70)
                        .opacity(0.6)
                        .clipped()
                }
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: app.player.currentTrack?.id)
    }

    private func platformImage(_ image: PlatformImage) -> Image {
        #if os(iOS)
        Image(uiImage: image)
        #else
        Image(nsImage: image)
        #endif
    }
}

#if os(iOS)
/// The system AirPlay / Bluetooth output picker.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = .tintColor
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

private struct SeekBar: View {
    @EnvironmentObject private var app: AppModel
    var barHeight: CGFloat = 44
    var trackColor = Color.secondary.opacity(0.35)

    var body: some View {
        GeometryReader { geo in
            let duration = max(app.player.duration, 0.1)
            let fraction = min(max(app.player.currentTime / duration, 0), 1)
            let thumbX = geo.size.width * fraction
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: 4)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: thumbX, height: 4)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 16, height: 16)
                    .offset(x: thumbX - 8)
            }
            .transaction { transaction in
                transaction.animation = nil
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let time = time(at: value.location.x, width: geo.size.width, duration: duration)
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            app.player.isScrubbing = true
                            app.player.currentTime = time
                        }
                    }
                    .onEnded { value in
                        let time = time(at: value.location.x, width: geo.size.width, duration: duration)
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            app.player.seek(to: time)
                        }
                    }
            )
        }
        .frame(height: barHeight)
        .accessibilityLabel("Playback position")
        .accessibilityValue(formatTime(app.player.currentTime))
    }

    private func time(at x: CGFloat, width: CGFloat, duration: TimeInterval) -> TimeInterval {
        let clamped = min(max(x, 0), max(width, 1))
        return duration * (clamped / max(width, 1))
    }
}

private struct ArtworkView: View {
    @EnvironmentObject private var app: AppModel
    var track: Track
    var side: CGFloat

    var body: some View {
        Group {
            if let image = app.player.artworkImage(for: track) {
                #if os(macOS)
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.32))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 80 ? 16 : 8, style: .continuous))
    }
}

#if os(iOS)
private struct FolderPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard isPresented, controller.presentedViewController == nil else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        context.coordinator.parent = self
        controller.present(picker, animated: true)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: FolderPickerPresenter

        init(parent: FolderPickerPresenter) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.isPresented = false
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.isPresented = false
        }
    }
}

#endif

#if os(macOS)
private struct LibrarySearchKeySync: View {
    var keys: LibrarySearchKeys
    var results: [Track]
    var index: Binding<Int>
    var play: (Track) -> Void

    var body: some View {
        Color.clear
            .onAppear { apply() }
            .onChange(of: results.map(\.id)) { _, _ in apply() }
            .onChange(of: index.wrappedValue) { _, _ in apply() }
    }

    private func apply() {
        keys.results = results
        keys.play = play
        keys.index = index
        if index.wrappedValue >= results.count {
            index.wrappedValue = max(results.count - 1, 0)
        }
    }
}

private struct SearchResultsDropdown: NSViewRepresentable {
    var isSearching: Bool
    var selection: Int
    var resultCount: Int
    var panel: AnyView

    func makeNSView(context: Context) -> DropdownAnchor {
        let view = DropdownAnchor(frame: .zero)
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: DropdownAnchor, context: Context) {
        context.coordinator.sync(anchor: nsView, isSearching: isSearching, resultCount: resultCount, panel: panel)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class DropdownAnchor: NSView {
        weak var coordinator: Coordinator?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.present()
        }
    }

    final class Coordinator {
        private var hosting: NSHostingView<AnyView>?
        private var panelWindow: NSPanel?
        private var resizeToken: NSObjectProtocol?
        private weak var anchor: NSView?
        private var isSearching = false
        private var resultCount = 0
        private var panelView = AnyView(EmptyView())

        func sync(anchor: NSView, isSearching: Bool, resultCount: Int, panel: AnyView) {
            self.anchor = anchor
            self.isSearching = isSearching
            self.resultCount = resultCount
            self.panelView = panel
            present()
        }

        func present() {
            guard let anchor, let window = anchor.window else { return }
            guard isSearching else {
                hide()
                return
            }
            let host = hosting ?? NSHostingView(rootView: panelView)
            host.rootView = panelView
            hosting = host
            let popup = panelWindow ?? makePanel()
            popup.contentView = host
            panelWindow = popup
            if popup.parent !== window {
                popup.parent?.removeChildWindow(popup)
                window.addChildWindow(popup, ordered: .above)
            }
            if resizeToken == nil {
                resizeToken = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    self?.place(in: window)
                }
            }
            place(in: window)
            popup.orderFront(nil)
        }

        private func makePanel() -> NSPanel {
            let popup = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 50),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            popup.isFloatingPanel = true
            popup.level = .popUpMenu
            popup.hasShadow = true
            popup.backgroundColor = .clear
            popup.isOpaque = false
            popup.hidesOnDeactivate = false
            popup.becomesKeyOnlyIfNeeded = true
            popup.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            return popup
        }

        private func hide() {
            guard let popup = panelWindow else { return }
            popup.orderOut(nil)
            popup.parent?.removeChildWindow(popup)
        }

        private func place(in window: NSWindow) {
            guard let popup = panelWindow else { return }
            let height = CGFloat(max(resultCount, 1)) * 34 + 16
            let width: CGFloat
            let origin: NSPoint
            if let field = searchField(in: window), field.bounds.width > 20, field.bounds.height > 8 {
                let onScreen = window.convertToScreen(field.convert(field.bounds, to: nil))
                width = onScreen.width
                origin = NSPoint(x: onScreen.minX, y: onScreen.minY - height - 4)
            } else {
                width = 280
                let content = window.convertToScreen(window.contentLayoutRect)
                origin = NSPoint(x: content.maxX - width - 8, y: content.maxY - height)
            }
            popup.setFrame(NSRect(x: origin.x, y: origin.y, width: width, height: height), display: true)
        }

        private func searchField(in window: NSWindow) -> NSView? {
            var roots: [NSView] = []
            if let root = window.contentView?.superview { roots.append(root) }
            for accessory in window.titlebarAccessoryViewControllers {
                roots.append(accessory.view)
            }
            for root in roots {
                if let field = findSearchField(in: root, searchOnly: true) { return field }
            }
            for root in roots {
                if let field = findSearchField(in: root, searchOnly: false) { return field }
            }
            return nil
        }

        private func findSearchField(in view: NSView, searchOnly: Bool) -> NSView? {
            if view is NSSearchField, view.frame.width > 40 { return view }
            if !searchOnly, let field = view as? NSTextField, field.isEditable, field.frame.width > 80 { return field }
            for subview in view.subviews {
                if let field = findSearchField(in: subview, searchOnly: searchOnly) { return field }
            }
            return nil
        }
    }
}

private final class LibrarySearchKeys: ObservableObject {
    var results: [Track] = []
    var play: ((Track) -> Void)?
    var index: Binding<Int>?
    private var token: Any?

    func start() {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    func stop() {
        if let token {
            NSEvent.removeMonitor(token)
        }
        token = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard !results.isEmpty, let index else { return event }
        guard let window = NSApp.keyWindow, window.canBecomeMain,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return event }
        switch event.keyCode {
        case 125:
            index.wrappedValue = min(index.wrappedValue + 1, results.count - 1)
            return nil
        case 126:
            index.wrappedValue = max(index.wrappedValue - 1, 0)
            return nil
        case 36, 76:
            guard results.indices.contains(index.wrappedValue) else { return event }
            let track = results[index.wrappedValue]
            let play = play
            DispatchQueue.main.async {
                play?(track)
            }
            return nil
        default:
            return event
        }
    }
}
#endif
