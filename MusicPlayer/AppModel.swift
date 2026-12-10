import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let library: LibraryStore
    let player: PlayerController
    let favorites: FavoritesStore
    let mediaLibrary: MediaLibraryStore
    let bookProgress: BookProgressStore

    @Published var songSort: SongSort {
        didSet { UserDefaults.standard.set(songSort.rawValue, forKey: Self.songSortKey) }
    }
    @Published var songSortOrder: SongSortOrder {
        didSet { UserDefaults.standard.set(songSortOrder.rawValue, forKey: Self.songSortOrderKey) }
    }

    private var cancellables = Set<AnyCancellable>()
    /// The last song counted towards the rating prompt, so each play counts once.
    private var countedTrackID: Track.ID?

    private init() {
        songSort = UserDefaults.standard.string(forKey: Self.songSortKey).flatMap(SongSort.init(rawValue:)) ?? .modified
        songSortOrder = UserDefaults.standard.string(forKey: Self.songSortOrderKey).flatMap(SongSortOrder.init(rawValue:)) ?? .descending
        let library = LibraryStore()
        let favorites = FavoritesStore()
        let mediaLibrary = MediaLibraryStore()
        let bookProgress = BookProgressStore()
        let player = PlayerController(library: library, mediaLibrary: mediaLibrary, bookProgress: bookProgress)
        self.library = library
        self.favorites = favorites
        self.mediaLibrary = mediaLibrary
        self.bookProgress = bookProgress
        self.player = player
        player.restore()
        library.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        player.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        ReviewPrompt.recordActiveDay()
        player.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.countSongIfListened(time) }
            .store(in: &cancellables)
        favorites.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        mediaLibrary.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// Counts a song for the rating prompt once it has played for a while.
    private func countSongIfListened(_ time: TimeInterval) {
        guard time >= ReviewPrompt.songListenThreshold,
              let id = player.currentTrack?.id, id != countedTrackID else { return }
        countedTrackID = id
        ReviewPrompt.recordSongPlayed()
        ReviewPrompt.recordActiveDay()
    }

    /// Folder tracks plus Media Library tracks when enabled.
    var allTracks: [Track] {
        library.tracks + mediaLibrary.tracks
    }

    var favoriteTracks: [Track] {
        favorites.resolvedTracks(from: allTracks)
    }

    func playSongInItsFolder(_ track: Track) {
        if track.isMediaLibraryItem {
            let albumTracks = mediaLibrary.tracks.filter {
                $0.artist == track.artist && $0.album == track.album
            }.sorted {
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            player.play(tracks: albumTracks.isEmpty ? [track] : albumTracks, startingAt: track)
            return
        }
        let parent = (track.relativePath as NSString).deletingLastPathComponent
        let songs = library.tracks.filter {
            $0.folderID == track.folderID && ($0.relativePath as NSString).deletingLastPathComponent == parent
        }
        let ordered = sortedSongs(songs, by: songSort, order: songSortOrder)
        player.play(tracks: ordered.isEmpty ? [track] : ordered, startingAt: track)
    }

    func playFavorites(startingAt track: Track? = nil) {
        let songs = favoriteTracks
        guard !songs.isEmpty else { return }
        let start = track ?? songs[0]
        player.play(tracks: songs, startingAt: start)
    }

    func toggleFavorite(_ track: Track) {
        favorites.toggle(track)
    }

    func resetLibrary() {
        player.clear()
        favorites.clear()
        bookProgress.clear()
        mediaLibrary.reset()
        library.reset()
    }

    private static let songSortKey = "MusicPlayer.songSort"
    private static let songSortOrderKey = "MusicPlayer.songSortOrder"
}
