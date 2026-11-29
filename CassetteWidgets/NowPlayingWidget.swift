import SwiftUI
import WidgetKit

struct NowPlayingWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), title: "Cassette", artist: "Nothing playing", isPlaying: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let entry = currentEntry()
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }

    private func currentEntry() -> NowPlayingEntry {
        let defaults = UserDefaults(suiteName: "group.com.mujassir.Cassette") ?? .standard
        let title = defaults.string(forKey: "Widget.title") ?? "Cassette"
        let artist = defaults.string(forKey: "Widget.artist") ?? "Nothing playing"
        let isPlaying = defaults.bool(forKey: "Widget.isPlaying")
        return NowPlayingEntry(date: Date(), title: title, artist: artist, isPlaying: isPlaying)
    }
}

struct NowPlayingEntry: TimelineEntry {
    var date: Date
    var title: String
    var artist: String
    var isPlaying: Bool
}

struct NowPlayingWidgetView: View {
    var entry: NowPlayingEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: entry.isPlaying ? "speaker.wave.2.fill" : "music.note")
                Text("Cassette")
                    .font(.caption.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(.secondary)
            Text(entry.title)
                .font(.headline)
                .lineLimit(2)
            Text(entry.artist)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding()
        .containerBackground(for: .widget) {
            Color(.secondarySystemBackground)
        }
    }
}

struct NowPlayingWidget: Widget {
    let kind = "CassetteNowPlaying"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowPlayingWidgetProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("Shows what Cassette is playing.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct CassetteWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
    }
}
