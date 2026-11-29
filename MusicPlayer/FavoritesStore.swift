import Combine
import Foundation

/// Ordered favorites (newest liked first). Keys are `Track.stableKey` values.
@MainActor
final class FavoritesStore: ObservableObject {
    @Published private(set) var keys: [String] = []

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL = AppGroup.sharedSupportDirectory) {
        fileURL = directory.appendingPathComponent("favorites.json")
        load()
    }

    func contains(_ track: Track) -> Bool {
        keys.contains(track.stableKey)
    }

    func contains(key: String) -> Bool {
        keys.contains(key)
    }

    func toggle(_ track: Track) {
        if contains(track) {
            remove(track)
        } else {
            add(track)
        }
    }

    func add(_ track: Track) {
        let key = track.stableKey
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        save()
    }

    func remove(_ track: Track) {
        keys.removeAll { $0 == track.stableKey }
        save()
    }

    func remove(key: String) {
        keys.removeAll { $0 == key }
        save()
    }

    func clear() {
        guard !keys.isEmpty else { return }
        keys = []
        save()
    }

    /// Resolves favorites against the current library; drops orphaned keys quietly.
    func resolvedTracks(from libraryTracks: [Track]) -> [Track] {
        let byKey = Dictionary(uniqueKeysWithValues: libraryTracks.map { ($0.stableKey, $0) })
        var result: [Track] = []
        var alive: [String] = []
        for key in keys {
            if let track = byKey[key] {
                result.append(track)
                alive.append(key)
            }
        }
        if alive.count != keys.count {
            keys = alive
            save()
        }
        return result
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? decoder.decode(FavoritesSnapshot.self, from: data) else {
            return
        }
        keys = snapshot.keys
    }

    private func save() {
        let snapshot = FavoritesSnapshot(keys: keys)
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
        AppGroup.defaults.set(keys, forKey: "Favorites.keys")
    }
}

private struct FavoritesSnapshot: Codable {
    var keys: [String]
}
