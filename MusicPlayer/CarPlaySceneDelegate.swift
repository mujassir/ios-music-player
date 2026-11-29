#if os(iOS)
import CarPlay
import Intents
import MediaPlayer
import UIKit

/// CarPlay Audio templates: library browse, favorites, on-device songs, search (text), now playing.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var searchTemplate: CPSearchTemplate?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            interfaceController.setRootTemplate(makeTabBar(), animated: true) { _, _ in }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        searchTemplate = nil
    }

    @MainActor
    private func makeTabBar() -> CPTabBarTemplate {
        let library = CPListTemplate(title: "Library", sections: [librarySection()])
        library.tabImage = UIImage(systemName: "music.note.list")

        let favorites = CPListTemplate(title: "Favorites", sections: [favoritesSection()])
        favorites.tabImage = UIImage(systemName: "heart.fill")

        let search = CPSearchTemplate()
        search.delegate = self
        searchTemplate = search

        let searchList = CPListTemplate(title: "Search", sections: [
            CPListSection(items: [
                CPListItem(text: "Search songs, artists, albums", detailText: "Say a title to Siri, or type here")
            ])
        ])
        searchList.tabImage = UIImage(systemName: "magnifyingglass")
        if let item = searchList.sections.first?.items.first as? CPListItem {
            item.handler = { [weak self] _, completion in
                guard let self, let search = self.searchTemplate else {
                    completion()
                    return
                }
                self.interfaceController?.pushTemplate(search, animated: true) { _, _ in
                    completion()
                }
            }
        }

        return CPTabBarTemplate(templates: [library, favorites, searchList])
    }

    @MainActor
    private func librarySection() -> CPListSection {
        let app = AppModel.shared
        var items: [CPListItem] = []

        let onPhone = CPListItem(
            text: "On This iPhone",
            detailText: "\(app.mediaLibrary.tracks.count) songs"
        )
        onPhone.handler = { [weak self] _, completion in
            Task { @MainActor in
                let template = CPListTemplate(
                    title: "On This iPhone",
                    sections: [self?.tracksSection(app.mediaLibrary.tracks) ?? CPListSection(items: [])]
                )
                self?.interfaceController?.pushTemplate(template, animated: true) { _, _ in completion() }
            }
        }
        items.append(onPhone)

        for folder in app.library.folders {
            let count = app.library.tracks.filter { $0.folderID == folder.id }.count
            let item = CPListItem(text: folder.name, detailText: "\(count) songs")
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    let tracks = app.library.tracks.filter { $0.folderID == folder.id }
                    let template = CPListTemplate(
                        title: folder.name,
                        sections: [self?.tracksSection(tracks) ?? CPListSection(items: [])]
                    )
                    self?.interfaceController?.pushTemplate(template, animated: true) { _, _ in completion() }
                }
            }
            items.append(item)
        }

        if items.isEmpty {
            items.append(CPListItem(text: "No library yet", detailText: "Add folders or songs in Cassette"))
        }
        return CPListSection(items: items)
    }

    @MainActor
    private func favoritesSection() -> CPListSection {
        tracksSection(AppModel.shared.favoriteTracks)
    }

    @MainActor
    private func tracksSection(_ tracks: [Track]) -> CPListSection {
        let limited = Array(tracks.prefix(50))
        let items: [CPListItem] = limited.map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { _, completion in
                Task { @MainActor in
                    AppModel.shared.playSongInItsFolder(track)
                    completion()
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

extension CarPlaySceneDelegate: CPSearchTemplateDelegate {
    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        Task { @MainActor in
            let results = Array(
                LibrarySearch.ranked(AppModel.shared.allTracks, query: searchText) {
                    [$0.title, $0.artist, $0.album]
                }.prefix(25)
            )
            let items: [CPListItem] = results.map { track in
                let item = CPListItem(text: track.title, detailText: "\(track.artist) · \(track.album)")
                item.handler = { _, completion in
                    Task { @MainActor in
                        AppModel.shared.playSongInItsFolder(track)
                        completion()
                    }
                }
                return item
            }
            completionHandler(items)
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        // Playback is handled by each CPListItem.handler; acknowledge selection.
        completionHandler()
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {}
}

/// Siri / media intent support — voice-first CarPlay search path.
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
