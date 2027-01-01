# Arsound iOS

Independent native music player for your iPhone and iPad, inspired by [Allvoid/arsound](https://github.com/Allvoid/arsound). SwiftUI, AVFoundation, system navigation and accessibility, iOS 17 and later.

[Русский](README.ru.md) · [Implementation plan and acceptance gates](PLAN.md) · [HIG checklist](docs/HIG.md) · [Privacy](docs/PRIVACY.md).

**Development is in progress until the exact simulator and device-build checks pass.**

Arsound iOS is a new implementation, not a port of SoundCloud's proprietary app or ReVanced Android patches. It plays audio you import from Files. It does not retrieve recordings from online services, alter ads, use private APIs, or claim affiliation or certification. Optional online discovery requests public metadata only and opens the original provider on an explicit tap. Public SoundCloud bookmarks, if used, open the original site on an explicit tap.

Source: GPL-3.0-only (see [LICENSE](LICENSE)). Upstream inspiration: Allvoid's Arsound, GPLv3; ReVanced is credited in the upstream project. No upstream Android code, logos, commercial artwork or recordings are bundled.

See [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) and [SoundCloud API Terms](https://developers.soundcloud.com/docs/api/terms-of-use).

## Features

- Files import with local, owned copies; local library, favorites, search, metadata edits and playlists.
- My Wave: finite personalized mix of imported tracks, listening-based ranking, early-skip cooldown,
  exclusion/restore, local history and learning controls; save the wave to a playlist or favorites.
- Managed local storage size (missing files reported separately).
- Online Discovery in Search: Audius public search and weekly charts (anonymous), Jamendo metadata with your own registered developer client ID, ListenBrainz public recommendation playlists by username. Results are session-only, attributed and link to provider pages; no audio is downloaded, no local listening history is uploaded. See [provider notes](docs/DISCOVERY.md).
- A native mini-player, Now Playing sheet, queue editing, system transport, seek, repeat, shuffle,
  sleep timer, paused restoration and playback interruption handling.
- User-provided plain or timed lyrics (LRC), native appearance preferences, public SoundCloud link
  bookmarks opened externally only by explicit action.
- Native SwiftUI navigation, SF Symbols, Dynamic Type, VoiceOver labels, light/dark,
  English and Russian UI.

## Build and test

On macOS, open the included `Arsound.xcodeproj` in compatible Xcode. To regenerate it after changing `project.yml`, use XcodeGen 2.49.1 or later:
```sh
xcodegen generate
open Arsound.xcodeproj
```
Select the Arsound scheme and an iPhone simulator. `swift test` runs the Foundation-only
package tests on macOS/Linux. See the GitHub Actions workflow for unsigned generic iOS builds
and simulator testing. To install on actual hardware requires your own signing identity.
