#if os(iOS)
import CarPlay
import Intents
import MediaPlayer
import UIKit

/// CarPlay Audio templates: library (folders → songs), search, favorites, now playing.
/// Voice: Siri assistant cell (`CPAssistantCellConfiguration.playMedia`) → `INPlayMediaIntent`
/// via `SiriMediaHandler`. Typed search uses `CPSearchTemplate` on iOS 27+.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var searchTab: CPListTemplate?
    private lazy var searchController = CarPlaySearchController(scene: self)

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            let tabBar = makeTabBar()
            tabBar.delegate = self
            interfaceController.setRootTemplate(tabBar, animated: true) { _, _ in }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        searchTab = nil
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
            sections: [librarySection()],
            assistantCellConfiguration: playMediaAssistant()
        )
        library.tabImage = UIImage(systemName: "music.note.list")
        if #available(iOS 27.0, *) {
            library.trailingNavigationBarButtons = [searchBarButton()]
        }

        let search = makeSearchTab()
        searchTab = search

        let favorites = CPListTemplate(
            title: "Favorites",
            sections: [favoritesSection()],
            assistantCellConfiguration: playMediaAssistant()
        )
        favorites.tabImage = UIImage(systemName: "heart.fill")

        return CPTabBarTemplate(templates: [library, search, favorites])
    }

    /// Folder list only — tapping a folder pushes that folder's songs.
    @MainActor
    private func librarySection() -> CPListSection {
        let app = AppModel.shared
        let folders = app.library.folders
        guard !folders.isEmpty else {
            return CPListSection(items: [
                CPListItem(text: "No library yet", detailText: "Add folders in Cassette")
            ])
        }

        let items: [CPListItem] = folders.map { folder in
            let tracks = app.library.tracks.filter { $0.folderID == folder.id }
            let item = CPListItem(
                text: folder.name,
                detailText: tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    let template = CPListTemplate(
                        title: folder.name,
                        sections: [self?.tracksSection(tracks) ?? CPListSection(items: [])]
                    )
                    self?.interfaceController?.pushTemplate(template, animated: true) { _, _ in completion() }
                }
            }
            return item
        }
        return CPListSection(items: items)
    }

    @MainActor
    private func makeSearchTab() -> CPListTemplate {
        var items: [CPListItem] = []
        if #available(iOS 27.0, *) {
            let typed = CPListItem(
                text: "Type to search",
                detailText: "Songs, artists, and albums"
            )
            typed.handler = { [weak self] _, completion in
                self?.presentSearch(completion)
            }
            items.append(typed)
        }
        let voice = CPListItem(
            text: "Voice with Siri",
            detailText: "Tap the Siri row above, or say “Hey Siri, play … in Cassette”"
        )
        items.append(voice)

        let template = CPListTemplate(
            title: "Search",
            sections: [CPListSection(items: items)],
            assistantCellConfiguration: playMediaAssistant()
        )
        if #available(iOS 27.0, *) {
            template.trailingNavigationBarButtons = [searchBarButton()]
        }
        template.tabImage = UIImage(systemName: "magnifyingglass")
        return template
    }

    @available(iOS 27.0, *)
    @MainActor
    private func searchBarButton() -> CPBarButton {
        CPBarButton(image: UIImage(systemName: "magnifyingglass") ?? UIImage()) { [weak self] _ in
            self?.presentSearch { }
        }
    }

    @MainActor
    func presentSearch(_ completion: @escaping () -> Void) {
        guard #available(iOS 27.0, *) else {
            completion()
            return
        }
        guard let controller = interfaceController else {
            completion()
            return
        }
        if controller.topTemplate is CPSearchTemplate {
            completion()
            return
        }
        let search = CPSearchTemplate()
        search.delegate = searchController
        controller.pushTemplate(search, animated: true) { _, _ in completion() }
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
        tracksSection(AppModel.shared.favoriteTracks)
    }

    @MainActor
    func tracksSection(_ tracks: [Track]) -> CPListSection {
        let limited = Array(tracks.prefix(50))
        let items: [CPListItem] = limited.map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    AppModel.shared.playSongInItsFolder(track)
                    self?.showNowPlaying(completion)
                }
            }
            return item
        }
        if items.isEmpty {
            return CPListSection(items: [CPListItem(text: "Nothing here", detailText: nil)])
        }
        return CPListSection(items: items)
    }
}

extension CarPlaySceneDelegate: CPTabBarTemplateDelegate {
    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectTemplate: CPTemplate) {
        guard #available(iOS 27.0, *),
              selectTemplate === searchTab else { return }
        // Open the keyboard search as soon as the Search tab is chosen.
        presentSearch { }
    }
}

/// Typed CarPlay search (iOS 27+ audio apps).
@MainActor
final class CarPlaySearchController: NSObject, CPSearchTemplateDelegate {
    private weak var scene: CarPlaySceneDelegate?

    init(scene: CarPlaySceneDelegate) {
        self.scene = scene
        super.init()
    }

    nonisolated func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        Task { @MainActor in
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                completionHandler([])
                return
            }
            let matches = LibrarySearch.ranked(AppModel.shared.allTracks, query: query) {
                [$0.title, $0.artist, $0.album]
            }
            let items: [CPListItem] = matches.prefix(CPListTemplate.maximumItemCount).map { track in
                let item = CPListItem(text: track.title, detailText: "\(track.artist) · \(track.album)")
                item.userInfo = track.id
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        AppModel.shared.playSongInItsFolder(track)
                        self?.scene?.showNowPlaying(completion)
                    }
                }
                return item
            }
            completionHandler(items)
        }
    }

    nonisolated func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            if let id = item.userInfo as? UUID,
               let track = AppModel.shared.allTracks.first(where: { $0.id == id }) {
                AppModel.shared.playSongInItsFolder(track)
                scene?.showNowPlaying(completionHandler)
            } else {
                // Handler on the list item may already have started playback.
                scene?.showNowPlaying(completionHandler)
            }
        }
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
