# Smile Media Streamer for iPhone and iPad

The iOS app for [Smile Media Streamer](https://github.com/SmileDaemon/smile-media-streamer). The PC runs the library server, and this app connects to it at home or, through Tailscale, from anywhere. Like the desktop and Android apps, it shows the server's own UI, so every library, player and settings feature works the same way. On top of that it adds what an iPhone needs.

It is native Swift (UIKit and WebKit, no third-party libraries) and needs iOS 16 or newer. It is the iOS counterpart of the Android app in the main repository, and follows it feature for feature where iOS allows.

| Feature | Where |
|---|---|
| First-run screen to pick the PC (address, or a `svv://connect?server=…` link) | `MainViewController.showSetup`, `SetupView` |
| Swipe from the left edge to step back, like Esc on the desktop (dialog → player → details → library) | `MainViewController.edgeSwipe` → `window.__androidBack` |
| Fullscreen video turns to landscape | `MainViewController.fullscreenChanged` |
| Lock screen, Control Center and headphone/Bluetooth controls | `NowPlaying` ↔ `window.__androidMedia` |
| 🎵 Music: song, artist, album and the album's cover on the lock screen, playing on with the screen locked | `NowPlaying` (playerState `kind: 'music'`; the cover comes from the PC with the sign-in cookie) |
| Screen stays on while a video plays; home indicator hides | bridge `keepScreenOn`, `prefersHomeIndicatorAutoHidden` |
| ⬇ Download and backups go to the Files app (On My iPhone › Smile Media Streamer) and keep going with the app closed; 📷 captures go to Photos | `Downloads` (background URL session) |
| Restore from file, 📥 upload from this device | WebKit's own file picker |
| "Can't reach your PC" screen with Try again / Wake the PC / Open Tailscale / Change PC | `MainViewController.showError`, `ErrorView` |
| Wake the PC (Wake-on-LAN) from that screen; home network only | `WakeOnLan`, bridge `saveWake`, `/api/wol` |
| Share sheet (watch-together invites) and a notification for "Continue … on this phone?" | bridge `share`, `notify` |
| The phone's own player (AVPlayerViewController): sound tracks and subtitles, AirPlay, picture-in-picture, background playback; also for videos on a linked PC or in the 🖧 cluster (info `nativeCluster`) | `NativePlayer`, bridge `playNative`, `window.__androidNativeDone` |
| New-episode alerts while the app is closed, with an alerts-only token | `Alerts` (BGAppRefreshTask), bridge `setAlerts`, `/api/alert-token` |
| A tapped notification opens that video (or the Announcements page) | `MainViewController.open` → `window.__androidOpen` / `__androidView` |
| Day / night colors follow the page; "Match my phone" follows iOS | bridge `setTheme`, `systemDark` |

## Installing it

iPhones only install apps signed under Apple's rules, so the app isn't handed out by the PC the way the Android `.apk` is. Each [release](https://github.com/SmileDaemon/smile-media-streamer-ios/releases) has an unsigned `SmileMediaStreamer.ipa` that a sideloading tool signs with your own Apple ID as it installs it.

- **SideStore or AltStore (recommended):** add this source once, then install Smile Media Streamer from it. New versions show up there.

      https://raw.githubusercontent.com/SmileDaemon/smile-media-streamer-ios/store/source.json

  **Added the old address?** Until version 0.1.1 the source was at `…/releases/latest/download/source.json`. That address stopped working when versions below 1.0 became pre-releases, so no new versions show up from it. In SideStore or AltStore, open **Sources**, remove the Smile Media Streamer source, then add the address above. The app stays installed with its settings. Remove the old one first, because both have the same identifier and a second one isn't accepted.

- **Sideloadly (Windows or Mac), or "+" in SideStore or AltStore:** download `SmileMediaStreamer.ipa` from the newest release and open it there.

AltServer (for AltStore) and Sideloadly run on Windows. They need iTunes and iCloud from Apple's website, not the Microsoft Store versions.

On iOS 16 and newer, turn on **Settings → Privacy & Security → Developer Mode** once, then open the app. With a free Apple ID the app runs for 7 days, then has to be signed again (SideStore and AltStore do that by themselves when they can reach their helper). A free Apple ID can have 3 such apps at a time. With a paid Apple Developer Program membership, an app lasts a year.

Then, on the PC, open Smile Media Streamer's **Settings → Other devices** for the PC's address, and type it into the app. The app's settings screen (Settings → This phone app) has Change PC and Open Tailscale.

**With a Mac and Xcode:** `brew install xcodegen`, `node scripts/build.js --project`, open `SmileMediaStreamer.xcodeproj`, choose your team under Signing & Capabilities, connect the iPhone and press Run.

## Reporting a bug

In the app, open **Settings → About → Report a bug**, or use the [bug form](https://github.com/SmileDaemon/smile-media-streamer/issues/new?template=bug_report.yml) in the main repository and pick **iOS app** under Device. All bug reports go there, the iPhone app's too. Settings → This phone app shows the app's version, and Settings → About shows the PC's.

## Building

    node scripts/build.js               # unsigned dist/SmileMediaStreamer.ipa
    node scripts/build.js --simulator   # a Debug build for the iPhone simulator
    node scripts/smoke.js               # runs that build in a simulator against a stand-in PC
    node scripts/build.js --project     # only the Xcode project

These need a Mac with Xcode, XcodeGen and Node.js. XcodeGen makes the Xcode project from `project.yml`, and xcodebuild compiles it without signing. The version comes from `VERSION`; the build number counts up with each build and never goes back to 1 (`BUILD_NUMBER` overrides it). The generated `.xcodeproj`, `build/` and `dist/` aren't kept in git, and neither is anything that signs the app.

**Without a Mac**, GitHub does it: the **Build** workflow (`.github/workflows/build.yml`) runs on GitHub's Mac machines for every push and pull request. It compiles the app, then `scripts/smoke.js` starts it in an iPhone simulator connected to a stand-in PC. From inside the app's web view, the test checks that the page gets the bridge, that the getters answer, and that a value sent to the app is still there after a reload. It also checks that a download link sends its file to the Files app under the PC's name, with the sign-in cookie. The run keeps the `.ipa` under **Artifacts** (SmileMediaStreamer-ios), plus a screenshot and the results (smoke-test).

## Releasing

Version numbers stay below 1.0 while Smile Media Streamer is still being finished. The first release came out as 1.0.0 before that rule; it counts as 0.1.0, and 0.1.1 follows it. Each new version needs a higher number than the last 0.x release, because SideStore only offers a higher number as an update (AltStore offers any change). Versions below 1.0 are published as pre-releases, so GitHub marks none of them Latest. The source's address doesn't depend on that: the workflow puts each release's `source.json` on the `store` branch (`scripts/publish-source.js`), which holds nothing else.

1. Put the new version in `VERSION`, and add a `## <version>` section at the top of `CHANGES.md`, written for the people who use the app.
2. Push, and check that the Build run passes.
3. Tag it: `git tag v0.1.3 && git push origin v0.1.3`. The workflow builds it again, checks that the tag matches `VERSION`, and publishes a release with the `.ipa`, `source.json` (`scripts/source.js`, the SideStore / AltStore source) and the notes. Then it puts that `source.json` on the `store` branch, where SideStore and AltStore read it.
4. If that last step fails, or for a release made before the `store` branch existed, run the **Source** workflow (Actions → Source → Run workflow) with the release's tag. It refuses a version older than the one already on the branch.

## How the page talks to the app

The page comes from the PC (`public/` in the main repository). The app gives it `window.android`, **the same bridge the Android app provides** (`Bridge.swift`), so the page's phone code (`android.js`, `mobile.js`, `theme.js`, `offline.js` and the `body.android-app` styles) works unchanged. `window.androidApp.platform` is `"ios"` (and `device` is `"iPhone"` or `"iPad"`), and `android.js` adds `body.ios-app` for the few places that differ. The user agent ends in `SmileVideoViewerIOS/<version>`, which the server (`lib/remote.js`) shows as "iPhone app" / "iPad app".

Android's bridge answers synchronously. A WKWebView can't do that, so the getters (`info`, `wakeInfo`, `alertsOn`, `alertToken`, `canWake`, `systemDark`) read values the app keeps up to date inside the page (`window.__svvIos.set`). Every other call is a message to the app (`MainViewController.userContentController`). The script is only installed for pages from the connected PC, and each message's origin is checked again. Links to other sites open in Safari, and only web, email and phone links leave the app at all.

A change to the PC's phone UI that needs the app to do something new lands in both repositories: the page in the main one, and the bridge here.

## Notes

- **Bundle id:** `local.videobrowser.companion`, the same as the Android app. SideStore and AltStore add your team's suffix when they sign it.
- **Icon:** `Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` is the main repository's `public/icon-512.png` enlarged to 1024 px on black (iOS icons can't be see-through). `Logo.imageset` is `public/icon-512.png` as it is. Make both again when the icon changes.
- **Accent color:** `Palette.accent` in `Screens.swift` and `AccentColor` in the asset catalog. Keep them in step with `--brand` in the main repository's `public/branding.css`.

## Different from the Android app

- **Saving videos inside the app for offline watching isn't available.** WebKit only gives apps service workers for addresses written into the app when it's built (App-Bound Domains), and every PC has its own address. The page sees this and leaves the option out. ⬇ Download saves a copy to the Files app instead, and the Files app plays MP4 files.
- **Background playback.** The 🎧 phone player keeps playing with the screen locked and goes into picture-in-picture when you leave the app. The page's own player follows WebKit's rules, which may pause a video when the app goes to the background.
- **The phone's own player** plays MP4, MOV and M4V itself. For other files (MKV, AVI, WebM…) it switches to the adaptive stream, which the PC converts as it plays. That stream has only the first sound track.
- **Wake-on-LAN.** iOS only lets apps send to a broadcast address with Apple's multicast entitlement, which a sideloaded app doesn't have. The app also sends the packet straight to the PC's own address, which works when the PC's network card still answers for it while asleep (most wired cards do).
- **New-episode alerts** run when iOS chooses: about hourly at best, less often on low battery, and not at all after the app was swiped away in the app switcher.
- **No back button.** Swipe from the left edge instead.
- **Updates come from SideStore or AltStore** (or wherever the app was installed), not from the PC. There's no Apple TV app.
