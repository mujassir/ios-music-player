import Foundation
import ZIPFoundation

/// Unpacks albums that come as ZIP files (Bandcamp downloads, for one) into a folder of their own.
///
/// Only songs Cassette plays and the album's cover image are kept; everything lands flat in one
/// folder named after the ZIP. Entries that try to leave the folder (`../`, absolute paths) make the
/// whole archive refused.
enum AlbumArchive {
    struct Unpacked {
        var folder: URL
        var songCount: Int
    }

    enum ImportError: LocalizedError {
        case unreadable
        case noSongs
        case unsafeEntry(String)
        case notEnoughSpace(needed: Int64)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "it isn\u{2019}t a ZIP file Cassette can read."
            case .noSongs:
                return "it has no songs Cassette can play."
            case .unsafeEntry(let path):
                return "it contains an unsafe path (\(path))."
            case .notEnoughSpace(let needed):
                let size = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                return "there isn\u{2019}t enough free space (it needs \(size))."
            }
        }
    }

    /// File names (without extension, lowercased) taken as the album's cover.
    static let coverNames: Set<String> = ["cover", "folder", "front", "album", "albumart"]
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png"]

    /// Unpacks `zip` into a new folder inside `directory`, reporting progress from 0 to 1.
    static func unpack(_ zip: URL, into directory: URL, progress: (Double) -> Void) throws -> Unpacked {
        let archive: Archive
        do {
            archive = try Archive(url: zip, accessMode: .read)
        } catch {
            throw ImportError.unreadable
        }

        var songs: [Entry] = []
        var cover: Entry?
        for entry in archive where entry.type == .file {
            let path = entry.path
            let components = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            if path.hasPrefix("/") || path.hasPrefix("\\") || components.contains("..") || path.contains(":") {
                throw ImportError.unsafeEntry(path)
            }
            guard let name = components.last, !name.hasPrefix("."),
                  !components.contains("__MACOSX") else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            let base = (name as NSString).deletingPathExtension.lowercased()
            if AudioFile.extensions.contains(ext) {
                songs.append(entry)
            } else if cover == nil, imageExtensions.contains(ext), coverNames.contains(base) {
                cover = entry
            }
        }
        guard !songs.isEmpty else { throw ImportError.noSongs }

        let kept = songs + (cover.map { [$0] } ?? [])
        let needed = kept.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
        let margin: Int64 = 50 * 1024 * 1024
        if let available = freeSpace(at: directory), needed + margin > available {
            throw ImportError.notEnoughSpace(needed: needed)
        }

        let folder = LibraryStore.uniqueURL(for: folderName(for: zip), in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var done: Int64 = 0
            progress(0)
            for entry in kept {
                let name = String(entry.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "")
                let destination: URL
                if let cover, entry.path == cover.path {
                    destination = folder.appendingPathComponent("cover." + (name as NSString).pathExtension.lowercased())
                } else {
                    destination = LibraryStore.uniqueURL(for: name, in: folder)
                }
                // Extracts in chunks straight to disk.
                _ = try archive.extract(entry, to: destination)
                done += Int64(entry.uncompressedSize)
                progress(needed > 0 ? Double(done) / Double(needed) : 1)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Unpacked(folder: folder, songCount: songs.count)
    }

    /// The cover image in the same folder as `file`, such as `cover.jpg` or `folder.jpg`.
    static func coverImage(nextTo file: URL) -> URL? {
        let folder = file.deletingLastPathComponent()
        let fileManager = FileManager.default
        for name in ["cover", "folder", "front", "album", "albumart"] {
            for ext in ["jpg", "jpeg", "png"] {
                for candidate in ["\(name).\(ext)", "\(name.capitalized).\(ext)", "\(name).\(ext)".uppercased()] {
                    let url = folder.appendingPathComponent(candidate)
                    if fileManager.fileExists(atPath: url.path) { return url }
                }
            }
        }
        return nil
    }

    /// The ZIP's name without its extension, made safe as a folder name.
    private static func folderName(for zip: URL) -> String {
        let raw = zip.deletingPathExtension().lastPathComponent
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Imported Album" : String(cleaned.prefix(120))
    }

    private static func freeSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
