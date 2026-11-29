import Foundation
import MediaPlayer

#if os(iOS)

/// Reads on-device Apple Media Library items (synced / downloaded). No MusicKit catalog streaming.
@MainActor
final class MediaLibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var authorization: MPMediaLibraryAuthorizationStatus = MPMediaLibrary.authorizationStatus()
    @Published private(set) var statusMessage = ""
    @Published private(set) var isLoading = false
    @Published var isEnabled = false

    private static let enabledKey = "MusicPlayer.MediaLibrary.enabled"

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        authorization = MPMediaLibrary.authorizationStatus()
        if isEnabled, authorization == .authorized {
            reload()
        }
    }

    var isAuthorized: Bool { authorization == .authorized }

    func requestAccessAndLoad() async {
        isLoading = true
        defer { isLoading = false }
        let status = await MPMediaLibrary.requestAuthorization()
        authorization = status
        guard status == .authorized else {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            statusMessage = status == .denied
                ? "Media Library access was denied. Enable it in Settings."
                : "Media Library access is not available."
            return
        }
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        reload()
    }

    func reload() {
        guard MPMediaLibrary.authorizationStatus() == .authorized else {
            tracks = []
            return
        }
        let query = MPMediaQuery.songs()
        let items = query.items ?? []
        var mapped: [Track] = []
        mapped.reserveCapacity(items.count)
        for item in items {
            guard let track = Self.map(item) else { continue }
            mapped.append(track)
        }
        tracks = mapped.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        statusMessage = tracks.isEmpty
            ? "No playable songs found on this iPhone."
            : "\(tracks.count) songs from this iPhone."
    }

    func reset() {
        tracks = []
        isEnabled = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        statusMessage = ""
    }

    func artworkImage(for track: Track) -> UIImage? {
        guard let pid = track.mediaPersistentID else { return nil }
        let predicate = MPMediaPropertyPredicate(value: pid, forProperty: MPMediaItemPropertyPersistentID)
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(predicate)
        return query.items?.first?.artwork?.image(at: CGSize(width: 600, height: 600))
    }

    func assetURL(for track: Track) -> URL? {
        guard let pid = track.mediaPersistentID else { return nil }
        let predicate = MPMediaPropertyPredicate(value: pid, forProperty: MPMediaItemPropertyPersistentID)
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(predicate)
        return query.items?.first?.assetURL
    }

    private static let mediaFolderID = UUID(uuidString: "00000000-0000-4000-8000-00000000MEDIA")!

    nonisolated private static func map(_ item: MPMediaItem) -> Track? {
        // Cloud-only / DRM items without a local asset cannot be played offline in Cassette.
        guard item.assetURL != nil else { return nil }
        let persistentID = item.persistentID
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = item.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = item.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = item.playbackDuration
        let trackNumber = item.albumTrackNumber
        let id = stableUUID(for: persistentID)
        return Track(
            id: id,
            folderID: mediaFolderID,
            relativePath: "media/\(persistentID)",
            title: (title?.isEmpty == false ? title! : "Unknown Title"),
            artist: (artist?.isEmpty == false ? artist! : "Unknown Artist"),
            album: (album?.isEmpty == false ? album! : "Unknown Album"),
            trackNumber: max(trackNumber, 0),
            duration: duration.isFinite ? duration : 0,
            artworkFilename: nil,
            modifiedAt: item.dateAdded,
            createdAt: item.dateAdded,
            mediaPersistentID: persistentID
        )
    }

    nonisolated private static func stableUUID(for persistentID: UInt64) -> UUID {
        // Namespace-style UUID from the persistent ID bits.
        var bytes: [UInt8] = Array(repeating: 0, count: 16)
        bytes[0] = 0xCE
        bytes[1] = 0x77
        bytes[2] = 0xE7
        bytes[3] = 0xE1
        for i in 0..<8 {
            bytes[8 + i] = UInt8((persistentID >> (8 * (7 - i))) & 0xff)
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

#else

@MainActor
final class MediaLibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var statusMessage = ""
    @Published private(set) var isLoading = false
    @Published var isEnabled = false
    var isAuthorized: Bool { false }

    func requestAccessAndLoad() async {
        statusMessage = "Media Library is available on iPhone and iPad."
    }

    func reload() {}

    func reset() {}
}

#endif
