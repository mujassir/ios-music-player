import Foundation

/// Decides when Cassette may ask for an App Store rating: only after real use, at most once per
/// version, and only at a calm moment.
///
/// Real use: opened on `requiredDays` different days and `requiredSongs` songs played (each listened
/// to for `songListenThreshold` seconds). Calm: nothing is playing, CarPlay isn't connected, and on Mac
/// the menu bar panel is closed. The caller asks right after the person returns to the library.
/// StoreKit decides in the end whether the prompt actually shows.
@MainActor
enum ReviewPrompt {
    static let requiredDays = 5
    static let requiredSongs = 20
    /// Different days of use before Settings shows the Rate Cassette row.
    static let rateRowRequiredDays = 3
    static let songListenThreshold: TimeInterval = 30

    /// Set by the CarPlay scene while a car is connected.
    static var carPlayConnected = false
    /// Set by the Mac menu bar panel while it is open.
    static var menuBarPanelOpen = false

    private static let daysKey = "ReviewPrompt.activeDays"
    private static let songsKey = "ReviewPrompt.songsPlayed"
    private static let askedVersionKey = "ReviewPrompt.askedVersion"

    private static var defaults: UserDefaults { .standard }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Call when the app opens or comes back to the foreground.
    static func recordActiveDay(_ date: Date = Date()) {
        let today = dayFormatter.string(from: date)
        var days = defaults.stringArray(forKey: daysKey) ?? []
        guard !days.contains(today) else { return }
        days.append(today)
        // Only the count matters; keep the list short.
        defaults.set(Array(days.suffix(requiredDays * 2)), forKey: daysKey)
    }

    /// Call once per song that was listened to for `songListenThreshold` seconds.
    static func recordSongPlayed() {
        let count = defaults.integer(forKey: songsKey)
        guard count < 10_000 else { return }
        defaults.set(count + 1, forKey: songsKey)
    }

    static var activeDays: Int { defaults.stringArray(forKey: daysKey)?.count ?? 0 }
    /// Whether Settings shows the Rate Cassette row. Separate from the automatic prompt below.
    static var showsRateRow: Bool { activeDays >= rateRowRequiredDays }
    static var songsPlayed: Int { defaults.integer(forKey: songsKey) }

    private static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// Whether to ask now. `isPlaying`: whether a song is playing right now.
    static func shouldAsk(isPlaying: Bool) -> Bool {
        activeDays >= requiredDays
            && songsPlayed >= requiredSongs
            && defaults.string(forKey: askedVersionKey) != currentVersion
            && !isPlaying
            && !carPlayConnected
            && !menuBarPanelOpen
    }

    /// Records that this version has asked, so it never asks again until the next version.
    static func markAsked() {
        defaults.set(currentVersion, forKey: askedVersionKey)
    }
}
