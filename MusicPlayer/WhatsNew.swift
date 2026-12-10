#if os(iOS)
import SwiftUI

/// A one-time "What's New" sheet shown the first time an updated Cassette opens.
/// New installs never see it; it only appears for versions listed in `releases`.
enum WhatsNew {
    struct Feature: Identifiable {
        var id: String { title }
        var symbol: String
        var title: String
        var detail: String
    }

    /// Features to show per version. A version with no entry shows nothing.
    static let releases: [String: [Feature]] = [
        // The App Store still has 1.3.0, so 1.4.3 is the first public 1.4 release:
        // its new features first, then the 1.4.0–1.4.2 highlights.
        "1.4.3": [
            Feature(
                symbol: "wifi",
                title: "Wi-Fi Transfer",
                detail: "Add songs from your computer\u{2019}s web browser over Wi-Fi. No cable or account needed."
            ),
            Feature(
                symbol: "doc.zipper",
                title: "Albums from ZIP files",
                detail: "Open a ZIP album, such as a Bandcamp download, and Cassette adds its songs and cover."
            ),
            Feature(
                symbol: "square.grid.2x2",
                title: "New tab bar",
                detail: "Now Playing, Library, Favorites and Settings are one tap away, with search from anywhere."
            ),
            Feature(
                symbol: "slider.vertical.3",
                title: "Equalizer and appearance",
                detail: "Shape the sound with presets or 10 bands, and choose Light or Dark, in Settings."
            ),
            Feature(
                symbol: "phone.arrow.down.left",
                title: "Picks up after calls",
                detail: "Music carries on by itself after a call, Siri or an alarm."
            ),
            Feature(
                symbol: "car.fill",
                title: "Better CarPlay",
                detail: "Back takes you to the folder or Favorites you\u{2019}re playing, and Now Playing has a search button for Siri."
            )
        ],
        // The App Store went from 1.3.0 to 1.4.2, so this also covers 1.4.0's highlights.
        "1.4.2": [
            Feature(
                symbol: "square.grid.2x2",
                title: "New tab bar",
                detail: "Now Playing, Library, Favorites and Settings are one tap away, with search from anywhere."
            ),
            Feature(
                symbol: "slider.vertical.3",
                title: "Equalizer and appearance",
                detail: "Shape the sound with presets or 10 bands, and choose Light or Dark, in Settings."
            ),
            Feature(
                symbol: "phone.arrow.down.left",
                title: "Picks up after calls",
                detail: "Music carries on by itself after a call, Siri or an alarm."
            ),
            Feature(
                symbol: "car.fill",
                title: "Better CarPlay",
                detail: "Back takes you to the folder or Favorites you\u{2019}re playing, and Now Playing has a search button for Siri."
            )
        ],
        "1.4.0": [
            Feature(
                symbol: "square.grid.2x2",
                title: "New tab bar",
                detail: "Now Playing, Library, Favorites and Settings are one tap away, with search from anywhere."
            ),
            Feature(
                symbol: "slider.vertical.3",
                title: "Equalizer",
                detail: "Pick a preset or shape the sound yourself with 10 bands, in Settings."
            ),
            Feature(
                symbol: "circle.lefthalf.filled",
                title: "Light and Dark",
                detail: "Choose System, Light or Dark in Settings."
            ),
            Feature(
                symbol: "headphones",
                title: "Audiobook mode",
                detail: "Speed sits beside the mode, and your choice stays until you change it."
            )
        ],
        "1.3.0": [
            Feature(
                symbol: "heart.fill",
                title: "Favorites",
                detail: "Tap the heart on any song, then play all your favorites in one place."
            ),
            Feature(
                symbol: "apps.iphone",
                title: "Home Screen widget",
                detail: "See what\u{2019}s playing at a glance, right from your Home Screen."
            ),
            Feature(
                symbol: "car.fill",
                title: "CarPlay, rebuilt",
                detail: "Browse your folders in the car, or say \u{201C}Hey Siri, play Jazz in Cassette.\u{201D}"
            )
        ]
    ]

    private static let lastSeenKey = "whatsNew.lastSeenVersion"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var currentFeatures: [Feature] { releases[releaseKey(currentVersion)] ?? [] }

    /// The `releases` key a version announces: its own entry, or else its `major.minor.0`
    /// entry, so a patch (1.3.1) shows the 1.3.0 features once and not again after 1.3.0.
    static func releaseKey(_ version: String) -> String {
        if releases[version] != nil { return version }
        let parts = version.split(separator: ".")
        guard parts.count >= 2 else { return version }
        return "\(parts[0]).\(parts[1]).0"
    }

    /// Decides once per launch whether to show the sheet, and records the version.
    /// - Parameter existingUser: true when this device already used an earlier Cassette
    ///   (versions before 1.3 never saved a "last seen" version, so we look for their data).
    @MainActor
    static func shouldShow(existingUser: Bool, defaults: UserDefaults = .standard) -> Bool {
        let current = currentVersion
        let lastSeen = defaults.string(forKey: lastSeenKey)
        guard lastSeen.map(releaseKey) != releaseKey(current) else { return false }

        let isUpdate = lastSeen != nil || existingUser
        guard isUpdate, !currentFeatures.isEmpty else {
            // New install, or nothing to announce: remember this version quietly.
            defaults.set(current, forKey: lastSeenKey)
            return false
        }
        return true
    }

    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(currentVersion, forKey: lastSeenKey)
    }

    /// Signs that an earlier version of Cassette was used on this device.
    @MainActor
    static func hasEarlierUse(_ app: AppModel, defaults: UserDefaults = .standard) -> Bool {
        if !app.library.folders.isEmpty || !app.library.tracks.isEmpty { return true }
        let earlierKeys = [
            "MusicPlayer.songSort",
            "MusicPlayer.songSortOrder",
            "MusicPlayer.EQPreset",
            "updateChecker.lastCheck"
        ]
        return earlierKeys.contains { defaults.object(forKey: $0) != nil }
    }
}

struct WhatsNewView: View {
    var features: [WhatsNew.Feature]
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    VStack(spacing: 8) {
                        Text("What\u{2019}s New in Cassette")
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                        Text("Version \(WhatsNew.currentVersion)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)

                    ForEach(features) { feature in
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: feature.symbol)
                                .font(.title)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(feature.title)
                                    .font(.headline)
                                Text(feature.detail)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 32)
            }

            Button(action: onContinue) {
                Text("Continue")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: 560)
        .interactiveDismissDisabled()
    }
}
#endif
