#if os(iOS)
import CarPlay
import Intents
import MediaPlayer
import UIKit

/// CarPlay Audio templates: library (folders → songs), favorites, now playing.
/// CarPlay doesn't give audio apps a typed search screen; voice search goes through Siri
/// (`SiriMediaHandler`).
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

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
    }

    @MainActor
    private func makeTabBar() -> CPTabBarTemplate {
        let library = CPListTemplate(title: "Library", sections: [librarySection()])
        library.tabImage = UIImage(systemName: "music.note.list")

        let favorites = CPListTemplate(title: "Favorites", sections: [favoritesSection()])
        favorites.tabImage = UIImage(systemName: "heart.fill")

        return CPTabBarTemplate(templates: [library, favorites])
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
    private func showNowPlaying(_ completion: @escaping () -> Void) {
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
    private func tracksSection(_ tracks: [Track]) -> CPListSection {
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
