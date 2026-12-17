#if os(iOS)
import AVFoundation
import CarPlay
import Combine
import Intents
import MediaPlayer
import UIKit

/// CarPlay Audio templates: Library (folders → songs), Favorites, Now Playing.
/// Voice: Siri assistant cell on the Library tab (`CPAssistantCellConfiguration.playMedia`) → `INPlayMediaIntent`
/// via `SiriMediaHandler`.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var libraryTemplate: CPListTemplate?
    private var favoritesTemplate: CPListTemplate?
    private var observers: Set<AnyCancellable> = []
    /// True while templates are being pushed (see `push(_:completion:)`).
    private var isPushing = false
    /// Watches the output volume while CarPlay is connected (see `observeMute()`).
    private var volumeObservation: NSKeyValueObservation?
    /// True when muting paused the song, so unmuting should play it again.
    private var pausedForMute = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            ReviewPrompt.carPlayConnected = true
            configureNowPlayingButtons()
            interfaceController.setRootTemplate(makeTabBar(), animated: false) { [weak self] _, _ in
                // Opening Cassette with a song loaded goes straight to Now Playing.
                self?.showNowPlayingFromSource()
            }
            observeLibrary()
            observeMute()
        }
    }

    /// Coming back to Cassette in CarPlay (from Maps, the Home screen or Siri) shows Now Playing.
    func sceneDidBecomeActive(_ scene: UIScene) {
        Task { @MainActor in showNowPlayingFromSource() }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        Task { @MainActor in ReviewPrompt.carPlayConnected = false }
        libraryTemplate = nil
        favoritesTemplate = nil
        observers.removeAll()
        volumeObservation = nil
        pausedForMute = false
        isPushing = false
    }

    // MARK: - Mute

    /// Muting in CarPlay pauses the song instead of letting it play on silently, and
    /// unmuting plays it again. Only a song that muting paused is resumed: one the driver
    /// paused stays paused. This relies on the car passing mute to iOS as a volume of 0.
    @MainActor
    private func observeMute() {
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            Task { @MainActor in self?.volumeChanged(to: volume) }
        }
        // Playing again by hand while muted means the driver wants it playing: forget the mute pause.
        AppModel.shared.player.$isPlaying
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pausedForMute = false }
            .store(in: &observers)
    }

    @MainActor
    private func volumeChanged(to volume: Float) {
        let player = AppModel.shared.player
        if volume <= 0 {
            guard player.isPlaying else { return }
            player.pause()
            pausedForMute = true
        } else if pausedForMute {
            pausedForMute = false
            if !player.isPlaying { player.play() }
        }
    }

    /// Siri row that starts a “play … in Cassette” media request (steering-wheel / Hey Siri too).
    @MainActor
    private func playMediaAssistant() -> CPAssistantCellConfiguration {
        CPAssistantCellConfiguration(
            position: .top,
            visibility: .always,
            assistantAction: .playMedia
        )
    }

    @MainActor
    private func makeTabBar() -> CPTabBarTemplate {
        let library = CPListTemplate(
            title: "Library",
            sections: librarySections(),
            assistantCellConfiguration: playMediaAssistant()
        )
        library.tabImage = UIImage(systemName: "music.note.list")
        libraryTemplate = library

        // No Siri row here: Favorites is a short list of songs to tap.
        let favorites = CPListTemplate(title: "Favorites", sections: favoritesSections())
        favorites.tabImage = UIImage(systemName: "heart.fill")
        favoritesTemplate = favorites

        return CPTabBarTemplate(templates: [library, favorites])
    }

    /// Keeps both tabs current when the library finishes loading or favorites change.
    @MainActor
    private func observeLibrary() {
        let app = AppModel.shared
        app.library.$tracks
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.libraryTemplate?.updateSections(self.librarySections())
                self.favoritesTemplate?.updateSections(self.favoritesSections())
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: .cassetteVoicePlaybackStarted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showNowPlayingFromSource() }
            .store(in: &observers)
        app.objectWillChange
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.favoritesTemplate?.updateSections(self.favoritesSections())
            }
            .store(in: &observers)
    }

    // MARK: - Library (folders)

    /// The top level skips each added folder and lists what is inside it: its subfolders, plus
    /// one row for songs that sit directly in it. An added folder with no subfolders is shown as itself.
    @MainActor
    private func librarySections() -> [CPListSection] {
        let library = AppModel.shared.library
        guard !library.tracks.isEmpty else {
            return [CPListSection(items: [
                CPListItem(text: "No library yet", detailText: "Add folders in Cassette")
            ])]
        }

        var items: [CPListItem] = []
        for root in library.folders {
            let tracks = library.tracks.filter { $0.folderID == root.id }
            guard !tracks.isEmpty else { continue }
            let level = CarPlayFolderLevel(tracks: tracks, path: "")
            for child in level.subfolders {
                items.append(folderItem(name: child.name, tracks: child.tracks, path: child.path))
            }
            if !level.songs.isEmpty {
                // Songs that are not in any subfolder: list them under the added folder's name.
                items.append(songsItem(name: root.name, songs: level.songs))
            }
        }
        items.sort { $0.text?.localizedCaseInsensitiveCompare($1.text ?? "") == .orderedAscending }
        return pagedSections([(nil, items)], title: "Library")
    }

    /// A folder row with its song count (counting songs in folders inside it too).
    @MainActor
    private func folderItem(name: String, tracks: [Track], path: String) -> CPListItem {
        let item = CPListItem(text: name, detailText: Self.songCount(tracks.count))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self else { return completion() }
                let template = self.folderTemplate(name: name, tracks: tracks, path: path)
                self.push([template], completion: completion)
            }
        }
        return item
    }

    /// The list for one folder: its subfolders, then the songs directly in it.
    @MainActor
    private func folderTemplate(name: String, tracks: [Track], path: String) -> CPListTemplate {
        let level = CarPlayFolderLevel(tracks: tracks, path: path)
        if level.subfolders.isEmpty {
            return CPListTemplate(title: name, sections: tracksSections(level.songs, title: name))
        }
        let folders = level.subfolders.map {
            folderItem(name: $0.name, tracks: $0.tracks, path: $0.path)
        }
        let songs = trackItems(level.songs)
        return CPListTemplate(title: name, sections: pagedSections([("Folders", folders), ("Songs", songs)], title: name))
    }

    /// A row for songs that sit directly in an added folder (not in a subfolder).
    @MainActor
    private func songsItem(name: String, songs: [Track]) -> CPListItem {
        let item = CPListItem(text: name, detailText: Self.songCount(songs.count))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self else { return completion() }
                let template = CPListTemplate(title: name, sections: self.tracksSections(songs, title: name))
                self.push([template], completion: completion)
            }
        }
        return item
    }

    // MARK: - Songs

    /// Shows Now Playing when a song is loaded (playing or paused), with the list it was played
    /// from underneath, so Back goes to that list: Favorites, or the song's folder in Library.
    /// Used when Cassette opens Now Playing by itself (connecting, returning to the app, Siri);
    /// tapping a song already pushes Now Playing on top of the list it was tapped in.
    @MainActor
    private func showNowPlayingFromSource() {
        let app = AppModel.shared
        guard let controller = interfaceController,
              let track = app.player.currentTrack,
              !isPushing,
              !(controller.topTemplate is CPNowPlayingTemplate) else { return }
        // Connecting calls this twice (the root template appearing, and the scene becoming
        // active). Without this, both runs pop and push the song's folder list, leaving it on
        // the stack twice, so Back from it seems to do nothing the first time.
        isPushing = true
        let tabBar = controller.rootTemplate as? CPTabBarTemplate
        let fromFavorites = isPlayingFavorites()
        if let tab = fromFavorites ? favoritesTemplate : libraryTemplate {
            tabBar?.select(tab)
        }
        controller.popToRootTemplate(animated: false) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                let lists = fromFavorites ? [] : self.folderTemplates(for: track)
                self.pushChain(lists + [CPNowPlayingTemplate.shared]) { [weak self] in
                    self?.isPushing = false
                }
            }
        }
    }

    /// Whether the queue is the Favorites list (started from Favorites, here or on the phone).
    /// Worked out from the queue, since it is restored from disk after a relaunch.
    @MainActor
    private func isPlayingFavorites() -> Bool {
        let app = AppModel.shared
        let queue = Set(app.player.queue.map(\.stableKey))
        guard !queue.isEmpty else { return false }
        let favorites = Set(app.favoriteTracks.map(\.stableKey))
        guard queue.isSubset(of: favorites) else { return false }
        // A folder whose songs are all favorites: it was played from the folder.
        guard let track = app.player.currentTrack, !track.isMediaLibraryItem else { return true }
        let parent = (track.relativePath as NSString).deletingLastPathComponent
        let folder = Set(app.library.tracks.filter {
            $0.folderID == track.folderID && ($0.relativePath as NSString).deletingLastPathComponent == parent
        }.map(\.stableKey))
        return queue != folder
    }

    /// The Library lists leading to `track`'s folder, as the user would open them.
    /// CarPlay allows 5 templates deep for audio apps. Keeping at most 2 folder lists leaves room
    /// for Now Playing and its Search screen (tab bar + 2 lists + Now Playing + Search);
    /// Back from the first kept list goes to Library.
    @MainActor
    private func folderTemplates(for track: Track) -> [CPTemplate] {
        let library = AppModel.shared.library
        guard !track.isMediaLibraryItem,
              let root = library.folders.first(where: { $0.id == track.folderID }) else { return [] }
        let rootTracks = library.tracks.filter { $0.folderID == root.id }
        let components = (track.relativePath as NSString).deletingLastPathComponent
            .split(separator: "/").map(String.init)
        guard !components.isEmpty else {
            // Songs directly in the added folder: the row under the folder's own name.
            let songs = CarPlayFolderLevel(tracks: rootTracks, path: "").songs
            return [CPListTemplate(title: root.name, sections: tracksSections(songs, title: root.name))]
        }
        var templates: [CPTemplate] = []
        for depth in 1...components.count {
            let path = components[0..<depth].joined(separator: "/")
            let below = rootTracks.filter { $0.relativePath.hasPrefix(path + "/") }
            templates.append(folderTemplate(name: components[depth - 1], tracks: below, path: path))
        }
        return Array(templates.suffix(2))
    }

    // MARK: - Search (Siri)

    /// CarPlay audio apps can't open Siri or a search screen themselves; the system's
    /// "Ask Siri to play…" row is how they offer voice search. Now Playing gets a search
    /// button that opens a list with that row.
    @MainActor
    private func configureNowPlayingButtons() {
        let image = UIImage(systemName: "magnifyingglass") ?? UIImage()
        let search = CPNowPlayingImageButton(image: image) { [weak self] _ in
            Task { @MainActor in self?.showSiriSearch() }
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([search])
    }

    @MainActor
    private func showSiriSearch() {
        guard let controller = interfaceController else { return }
        // Audio apps may go 5 templates deep. When Now Playing is already that deep, go to
        // the Library tab instead: its top row is the same Siri row.
        if controller.templates.count >= 5 {
            if let tabBar = controller.rootTemplate as? CPTabBarTemplate, let library = libraryTemplate {
                tabBar.select(library)
            }
            controller.popToRootTemplate(animated: true, completion: nil)
            return
        }
        let template = CPListTemplate(
            title: "Search",
            sections: [],
            assistantCellConfiguration: playMediaAssistant()
        )
        template.emptyViewTitleVariants = ["Ask Siri to play a song, artist or album"]
        template.emptyViewSubtitleVariants = ["Tap the row above, or say “Hey Siri, play … in Cassette”."]
        push([template])
    }

    /// Pushes templates, one push at a time. A request that arrives while another is still
    /// pushing (a second tap, or Now Playing asked for twice) is dropped: otherwise the same
    /// list lands on the stack twice and Back has to be pressed twice to leave it.
    @MainActor
    private func push(_ templates: [CPTemplate], completion: @escaping () -> Void = {}) {
        guard interfaceController != nil, !isPushing, !templates.isEmpty else {
            completion()
            return
        }
        isPushing = true
        pushChain(templates) { [weak self] in
            self?.isPushing = false
            completion()
        }
    }

    /// Pushes templates one after another; only the last one animates.
    @MainActor
    private func pushChain(_ templates: [CPTemplate], done: @escaping @MainActor () -> Void) {
        guard let controller = interfaceController, let first = templates.first else { return done() }
        let rest = Array(templates.dropFirst())
        controller.pushTemplate(first, animated: rest.isEmpty) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return done() }
                self.pushChain(rest, done: done)
            }
        }
    }

    @MainActor
    func showNowPlaying(_ completion: @escaping () -> Void) {
        guard let controller = interfaceController,
              !(controller.topTemplate is CPNowPlayingTemplate) else {
            completion()
            return
        }
        push([CPNowPlayingTemplate.shared], completion: completion)
    }

    @MainActor
    private func favoritesSections() -> [CPListSection] {
        // Same order and queue as the phone's Favorites list (newest liked first), so
        // next/previous step through Favorites rather than the song's folder.
        let items = trackItems(AppModel.shared.favoriteTracks, sorted: false) { track in
            AppModel.shared.playFavorites(startingAt: track)
        }
        return pagedSections([(nil, items)], title: "Favorites")
    }

    @MainActor
    private func tracksSections(_ tracks: [Track], title: String) -> [CPListSection] {
        pagedSections([(nil, trackItems(tracks))], title: title)
    }

    /// Fits rows into one CarPlay list. CarPlay shows at most `maxItems` rows and silently
    /// drops the rest, so a longer list shows `maxItems - 1` rows and ends with a "More" row
    /// that opens the next page (which pages the same way).
    @MainActor
    private func pagedSections(_ groups: [(header: String?, items: [CPListItem])], title: String) -> [CPListSection] {
        let groups = groups.filter { !$0.items.isEmpty }
        guard !groups.isEmpty else {
            return [CPListSection(items: [CPListItem(text: "Nothing here", detailText: nil)])]
        }
        let total = groups.reduce(0) { $0 + $1.items.count }
        let room = total <= Self.maxItems ? total : Self.maxItems - 1

        var page: [(header: String?, items: [CPListItem])] = []
        var rest: [(header: String?, items: [CPListItem])] = []
        var used = 0
        for group in groups {
            let take = min(group.items.count, room - used)
            if take > 0 {
                page.append((group.header, Array(group.items.prefix(take))))
                used += take
            }
            if take < group.items.count {
                rest.append((group.header, Array(group.items.dropFirst(take))))
            }
        }

        if !rest.isEmpty {
            let remaining = total - used
            let nextPage = rest
            let more = CPListItem(text: "More", detailText: remaining == 1 ? "1 more" : "\(remaining) more")
            more.accessoryType = .disclosureIndicator
            more.handler = { [weak self] _, completion in
                Task { @MainActor in
                    guard let self else { return completion() }
                    let template = CPListTemplate(title: title, sections: self.pagedSections(nextPage, title: title))
                    self.push([template], completion: completion)
                }
            }
            // The More row sits at the end of the last section shown.
            page[page.count - 1].items.append(more)
        }
        return page.map { Self.section($0.items, header: $0.header) }
    }

    @MainActor
    private static func section(_ items: [CPListItem], header: String?) -> CPListSection {
        if let header {
            return CPListSection(items: items, header: header, sectionIndexTitle: nil)
        }
        return CPListSection(items: items)
    }

    @MainActor
    private func trackItems(
        _ tracks: [Track],
        sorted: Bool = true,
        play: @escaping @MainActor (Track) -> Void = { AppModel.shared.playSongInItsFolder($0) }
    ) -> [CPListItem] {
        let app = AppModel.shared
        let ordered = sorted ? sortedSongs(tracks, by: app.songSort, order: app.songSortOrder) : tracks
        return ordered.map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    play(track)
                    self?.showNowPlaying(completion)
                }
            }
            return item
        }
    }

    /// The most rows to put in one list. CarPlay's limit varies by car; one row is kept spare
    /// (the Library tab's Siri row may count against it), so the More row is never the one cut.
    @MainActor
    private static var maxItems: Int { max(CPListTemplate.maximumItemCount - 1, 2) }

    private static func songCount(_ count: Int) -> String {
        count == 1 ? "1 song" : "\(count) songs"
    }
}

/// One level of an added folder: the folders directly inside `path` (each with every song
/// beneath it) and the songs that sit directly in `path`.
struct CarPlayFolderLevel {
    struct Subfolder {
        var name: String
        var path: String
        var tracks: [Track]
    }

    var subfolders: [Subfolder] = []
    var songs: [Track] = []

    /// - Parameters:
    ///   - tracks: songs from one added folder, all at or below `path`.
    ///   - path: a folder path relative to the added folder ("" for its top).
    init(tracks: [Track], path: String) {
        let prefix = path.isEmpty ? "" : path + "/"
        var children: [String: [Track]] = [:]
        for track in tracks {
            guard track.relativePath.hasPrefix(prefix) else { continue }
            let rest = String(track.relativePath.dropFirst(prefix.count))
            if let slash = rest.firstIndex(of: "/") {
                children[String(rest[..<slash]), default: []].append(track)
            } else {
                songs.append(track)
            }
        }
        subfolders = children
            .map { Subfolder(name: $0.key, path: prefix + $0.key, tracks: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Siri / media intent support — voice search path (all iOS versions).
final class CassetteIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        Task { @MainActor in
            let queryParts = [
                intent.mediaSearch?.mediaName,
                intent.mediaSearch?.artistName,
                intent.mediaSearch?.albumName
            ].compactMap { $0 }.filter { !$0.isEmpty }
            let query = queryParts.joined(separator: " ")
            let app = AppModel.shared
            let matches = LibrarySearch.ranked(app.allTracks, query: query) {
                [$0.title, $0.artist, $0.album]
            }
            guard let track = matches.first else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            app.playSongInItsFolder(track)
            completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
        }
    }
}
#endif
