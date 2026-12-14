# Cassette 1.4.4 (build 1)

Uploaded to TestFlight on 14 December 2026 from `feature/more-apps` (cut from `develop` at 1.4.3 (2), which is waiting for review). Submit once 1.4.3 is approved. No What's New sheet entry: the change is small.

## What's New in This Version

---

More from Mujassir: find the developer's other apps, RunCheck and Offload, in Settings and open their App Store pages without leaving Cassette.

---

## App Review notes

Same as 1.4.3 (see release-1.4.3.md), plus:

NEW IN 1.4.4
a) More from Mujassir (Settings > About > More from Mujassir) lists the developer's other two apps, RunCheck and Offload. Tapping one shows its page in Apple's in-app App Store sheet (StoreKit SKStoreProductViewController); if the page can't load, it opens the App Store app. There are no links to other stores and no incentives, and Cassette sends nothing anywhere.

EXTERNAL SERVICES (replaces section 4 of review-notes.md)
None. The network requests are the update check to Apple's App Store lookup service (itunes.apple.com/lookup, app ID and country code only), at most once a day, and Apple's in-app App Store page (StoreKit) when the person opens one of the developer's other apps from Settings > More from Mujassir. Cassette includes no third-party SDKs, analytics, advertising, authentication, payment or AI services. Everything else runs on the device using Apple frameworks (SwiftUI, AVFoundation, MediaPlayer).
