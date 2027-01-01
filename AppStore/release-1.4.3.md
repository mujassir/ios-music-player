# Cassette 1.4.3 (build 2)

The App Store has 1.3.0, so this is the first public release of the 1.4 work (see release-1.4.md and release-1.4.2.md). 1.4.2 never went live.

## What's New in This Version

---

Wi-Fi Transfer: add songs from a computer on the same Wi-Fi network, or one joined to your iPhone's Personal Hotspot. Open the address Cassette shows in the computer's web browser, enter the PIN, and drop in your files. No cable or account needed.

Albums from ZIP files: open a ZIP album, such as a Bandcamp download, from Files, Safari or the share sheet. Cassette adds the songs in their own folder, with the album cover.

New tab bar on iPhone: Now Playing, Library, Favorites and Settings are one tap away, and search opens from any tab with your recent searches.

Your own equalizer: set 10 bands yourself in Settings, alongside the Bass Boost, Treble Boost and Spoken Word presets.

Appearance: System, Light or Dark.

Audiobook mode: playback speed sits beside the mode, and the mode you pick stays until you change it.

Music picks up where it left off after a phone call, Siri, an alarm or another interruption.

CarPlay: Back from Now Playing takes you to the folder or Favorites list you're playing, and Now Playing has a search button for asking Siri.

---

## App Review notes

Same as 1.4.2 (see release-1.4.2.md), plus:

NEW IN 1.4.3
a) Wi-Fi Transfer (Settings > Wi-Fi Transfer, or "Add from a Computer over Wi-Fi" on the welcome screen). It runs a small web server on the device's Wi-Fi or Personal Hotspot network (never cellular), on a random port, while that screen is open; with neither connected it shows how to connect and waits; it stops when the screen closes or after 10 minutes without activity. A browser on the same network opens the address shown and enters the 6-digit PIN shown on screen; five wrong PINs stop it. Only audio files Cassette plays (and ZIP albums) are accepted and saved into the app's own Inbox. The local network permission (NSLocalNetworkUsageDescription) is asked for this. Nothing is sent to any server; files go from the person's own computer to their device.
b) ZIP albums: Cassette appears in "Open in…" for ZIP files. It unpacks only audio files and a cover image into a new folder. To try it, open AppStore/review-sample-music.zip or any ZIP of MP3s.
c) Rating prompt: the system StoreKit review prompt, at most once per version, after real use (5 days, 20 songs). Settings > About has Rate Cassette.
