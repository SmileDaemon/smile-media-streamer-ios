# What's new

Newest first. `scripts/source.js` copies the section for the version being released into the release notes and into SideStore and AltStore, so write it for the people who use the app, with each paragraph on one line (SideStore shows line breaks as they are). Changes not released yet wait under "Not released yet"; rename that heading to the version when releasing.

## Not released yet

- Music from your PC's 🎵 Music shows the song, the artist, the album and its cover on the lock screen and in Control Center, and keeps playing with the screen locked.
- Videos from your linked PCs (🖧) can play in the phone's own player too: tap 🎧 Phone player. Where you stopped is saved.
- The SideStore / AltStore source has a new address that won't change again: https://raw.githubusercontent.com/SmileDaemon/smile-media-streamer-ios/store/source.json. Versions below 1.0 are now marked as pre-releases, so the old address (ending in releases/latest/download/source.json) stopped working. If you added the old one, open Sources, remove it, then add the new one. The app stays installed with its settings.

## 0.1.1

- If iOS's background download service can't be reached, ⬇ Download now fetches the file inside the app instead of failing. Keep the app open until the download is done.
- Version numbers now stay below 1.0 while Smile Media Streamer is still being finished, so this version follows 1.0.0, which now counts as 0.1.0. AltStore offers it as an update. SideStore only offers higher numbers, so if you have 1.0.0, install this version once by hand: download SmileMediaStreamer.ipa from this version's GitHub release and add it with "+" in SideStore. It replaces 1.0.0 and keeps your settings, and later versions update as usual.

## 0.1.0 (published as 1.0.0)

The first version of Smile Media Streamer for iPhone and iPad. It connects to the PC running Smile Media Streamer and shows your whole library, with the iPhone's own touches:

- swipe from the left edge to go back,
- lock-screen and headphone controls, AirPlay and picture-in-picture,
- downloads that keep going with the app closed, saved to the Files app,
- new-episode alerts,
- waking the PC from its sleep.
