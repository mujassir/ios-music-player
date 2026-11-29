import Foundation

/// Per-title resume for audiobook mode (independent of the global music resume queue).
@MainActor
final class BookProgressStore {
    private var positions: [String: BookProgress] = [:]
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL = AppGroup.sharedSupportDirectory) {
        fileURL = directory.appendingPathComponent("book-progress.json")
        load()
    }

    func progress(for track: Track) -> BookProgress? {
        positions[track.stableKey]
    }

    func save(track: Track, position: TimeInterval, rate: Float) {
        positions[track.stableKey] = BookProgress(
            position: max(0, position),
            rate: rate,
            updatedAt: Date()
        )
        persist()
    }

    func clear() {
        positions = [:]
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? decoder.decode([String: BookProgress].self, from: data) else { return }
        positions = snapshot
    }

    private func persist() {
        guard let data = try? encoder.encode(positions) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

struct BookProgress: Codable, Hashable {
    var position: TimeInterval
    var rate: Float
    var updatedAt: Date
}
