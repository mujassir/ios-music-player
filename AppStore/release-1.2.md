# Cassette 1.2.0 (build 3)

## What's New in This Version

---

Favorites: tap the heart on any song, then play all your favorites from the library.

On This iPhone: play songs already saved in the Music app, alongside your folders.

CarPlay: browse folders in Library, Favorites, and Search (type or ask Siri).

Audiobook mode: change playback speed, skip back 15 or forward 30 seconds, and pick up where you left off in each book.

Sleep timer: stop playback after a set time or at the end of the song.

Widget: see what's playing on your Home Screen.

Add audio files from Files or the Share sheet, not just whole folders.

Search highlights what you type in the results.

Cassette tells you when a new version is on the App Store.

---

## App Review notes (full text, replaces earlier notes)

---

1. WALKTHROUGH
No screen recording is attached to this update; we can provide one on request. From launch: add a music folder, play songs, use search and Now Playing, then go to the Home Screen to see playback continue in the background, controlled from the Lock Screen and Control Center. Cassette has no accounts, no user-generated content and no paid content.

2. PURPOSE AND TARGET AUDIENCE
Cassette is an offline music player for people who already own music files (for example ripped CDs, purchased downloads or their own recordings) and want to play them on iPhone or iPad without streaming, a subscription, an account or an internet connection, such as on flights, while travelling or with poor signal. The user picks one or more folders in the Files app; Cassette indexes the audio inside (MP3, M4A, AAC, ALAC, FLAC, WAV, AIFF) and plays it with background audio and Lock Screen controls. Files are never copied or uploaded.

3. SETUP AND MAIN FEATURES
No login or account is needed.
a) Sample files: download https://github.com/mujassir/ios-music-player/raw/main/AppStore/review-sample-music.zip on the device, open it in the Files app to unzip, and move the "Music" folder to On My iPhone (any MP3 or M4A files also work).
b) Open Cassette and tap "Choose Music Folder", browse to the "Music" folder and tap Open.
c) The library lists each folder with its song count. Tap a folder, then tap a song to play it; the rest of the folder is queued.
d) Search matches song titles, artists and albums.
e) Tap the song in the play bar to open Now Playing: artwork, seek bar, shuffle and repeat.
f) Lock the device: audio keeps playing and can be controlled from the Lock Screen and Control Center.

4. EXTERNAL SERVICES
None, apart from one request: about once a day Cassette asks Apple's App Store lookup service (itunes.apple.com/lookup) for its latest version number, sending only the app ID and a country code, so it can offer an update. No third-party SDKs, analytics, advertising, authentication, payment or AI services. Everything else runs on the device using Apple frameworks (SwiftUI, AVFoundation, MediaPlayer, WidgetKit, CarPlay, App Intents).

5. REGIONAL DIFFERENCES
None. The app works the same in every region where it is available.

6. REGULATED INDUSTRY / THIRD-PARTY MATERIAL
Not applicable. Cassette ships with no music or other third-party content and plays only files the user already has. The sample files are synthesized test tones with fictional titles, made for this review.

FROM 1.1 (updated for build 3)
CarPlay (CarPlay Audio entitlement granted): Library (folders → songs), Search (typed on iOS 27+, plus Siri row), and Favorites tabs; picking a song opens Now Playing. Siri: "Hey Siri, play Road Trip in Cassette" or "Hey Siri, shuffle Cassette", or tap the Siri row in CarPlay. Reset: tap Reset under Add Folder and Rescan, then Reset to confirm (files are not deleted).

NEW IN 1.2
a) Favorites: tap the heart on a song; Favorites appears in the library once it has songs.
b) On This iPhone: plays songs already saved in the Music app. iOS asks for Media & Apple Music access (purpose string: "Cassette can play songs already on this iPhone when you allow access. Music stays on your device."). Declining only hides this section.
c) Audiobook mode: playback speed, skip back 15 / forward 30 seconds, and resume position per book.
d) Sleep timer: after a set time or at the end of the song.
e) Now Playing widget for the Home Screen.
f) Add audio files from Files or the Share sheet, not just whole folders.
g) Search highlights the typed text; an update prompt shows when a new version is on the App Store.
h) CarPlay Search tab and Siri assistant cell for voice play (build 3).

---
