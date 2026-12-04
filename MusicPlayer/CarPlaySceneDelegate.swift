#if os(iOS)
import CarPlay
import Combine
import Intents
import MediaPlayer
import UIKit

/// CarPlay Audio templates: Library (folders → songs), Favorites, Now Playing.
/// Voice: Siri assistant cell (`CPAssistantCellConfiguration.playMedia`) → `INPlayMediaIntent`
/// via `SiriMediaHandler`.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var libraryTemplate: CPListTemplate?
    private var favoritesTemplate: CPListTemplate?
    private var observers: Set<AnyCancellable> = []

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            interfaceController.setRootTemplate(makeTabBar(), animated: false) { [weak self] _, _ in
                // Opening Cassette with a song loaded goes straight to Now Playing.
                self?.showNowPlayingIfLoaded()
            }
            observeLibrary()
        }
    }

    /// Coming back to Cassette in CarPlay (from Maps, the Home screen or Siri) shows Now Playing.
    func sceneDidBecomeActive(_ scene: UIScene) {
        Task { @MainActor in showNowPlayingIfLoaded() }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        libraryTemplate = nil
        favoritesTemplate = nil
        observers.removeAll()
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

        let favorites = CPListTemplate(
            title: "Favorites",
            sections: [favoritesSection()],
            assistantCellConfiguration: playMediaAssistant()
        )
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
                self.favoritesTemplate?.updateSections([self.favoritesSection()])
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: .cassetteVoicePlaybackStarted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showNowPlaying { } }
            .store(in: &observers)
        app.objectWillChange
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.favoritesTemplate?.updateSections([self.favoritesSection()])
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
        return [CPListSection(items: Array(items.prefix(Self.maxItems)))]
    }

    /// A folder row with its song count (counting songs in folders inside it too).
    @MainActor
    private func folderItem(name: String, tracks: [Track], path: String) -> CPListItem {
        let item = CPListItem(text: name, detailText: Self.songCount(tracks.count))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self else { return completion() }
                let level = CarPlayFolderLevel(tracks: tracks, path: path)
                let template: CPListTemplate
                if level.subfolders.isEmpty {
                    template = CPListTemplate(title: name, sections: [self.tracksSection(level.songs)])
                } else {
                    var sections: [CPListSection] = []
                    let folders = level.subfolders.map {
                        self.folderItem(name: $0.name, tracks: $0.tracks, path: $0.path)
                    }
                    sections.append(CPListSection(items: Array(folders.prefix(Self.maxItems)), header: "Folders", sectionIndexTitle: nil))
                    let room = Self.maxItems - folders.count
                    if !level.songs.isEmpty, room > 0 {
                        let songs = self.trackItems(level.songs, limit: room)
                        sections.append(CPListSection(items: songs, header: "Songs", sectionIndexTitle: nil))
                    }
                    template = CPListTemplate(title: name, sections: sections)
                }
                self.interfaceController?.pushTemplate(template, animated: true) { _, _ in completion() }
            }
        }
        return item
    }

    /// A row for songs that sit directly in an added folder (not in a subfolder).
    @MainActor
    private func songsItem(name: String, songs: [Track]) -> CPListItem {
        let item = CPListItem(text: name, detailText: Self.songCount(songs.count))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self else { return completion() }
                let template = CPListTemplate(title: name, sections: [self.tracksSection(songs)])
                self.interfaceController?.pushTemplate(template, animated: true) { _, _ in completion() }
            }
        }
        return item
    }

    // MARK: - Songs

    /// Shows Now Playing when a song is loaded (playing or paused); otherwise stays on the tabs.
    @MainActor
    private func showNowPlayingIfLoaded() {
        guard AppModel.shared.player.currentTrack != nil else { return }
        showNowPlaying { }
    }

    @MainActor
    func showNowPlaying(_ completion: @escaping () -> Void) {
        guard let controller = interfaceController,
              !(controller.topTemplate is CPNowPlayingTemplate) else {
            completion()
            return
        }
        controller.pushTemplate(CPNowPlayingTemplate.shared, animated: true) { _, _ in completion() }
    }

    @MainActor
    private func favoritesSection() -> CPListSection {
        // Same order and queue as the phone's Favorites list (newest liked first), so
        // next/previous step through Favorites rather than the song's folder.
        let items = trackItems(AppModel.shared.favoriteTracks, limit: Self.maxItems, sorted: false) { track in
            AppModel.shared.playFavorites(startingAt: track)
        }
        return section(items)
    }

    @MainActor
    func tracksSection(_ tracks: [Track]) -> CPListSection {
        section(trackItems(tracks, limit: Self.maxItems))
    }

    @MainActor
    private func section(_ items: [CPListItem]) -> CPListSection {
        if items.isEmpty {
            return CPListSection(items: [CPListItem(text: "Nothing here", detailText: nil)])
        }
        return CPListSection(items: items)
    }

    @MainActor
    private func trackItems(
        _ tracks: [Track],
        limit: Int,
        sorted: Bool = true,
        play: @escaping @MainActor (Track) -> Void = { AppModel.shared.playSongInItsFolder($0) }
    ) -> [CPListItem] {
        let app = AppModel.shared
        let ordered = sorted ? sortedSongs(tracks, by: app.songSort, order: app.songSortOrder) : tracks
        return ordered.prefix(limit).map { track in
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

    /// The most rows CarPlay shows in one list (it varies by car; at least 12).
    @MainActor
    private static var maxItems: Int { max(CPListTemplate.maximumItemCount, 12) }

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
