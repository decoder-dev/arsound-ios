# Crossound iOS

**Developed by [decoder-dev](https://github.com/decoder-dev)**. Crossound (formerly Arsound iOS) is an independent native music player for your iPhone and iPad, inspired by [Allvoid/arsound](https://github.com/Allvoid/arsound). SwiftUI, AVFoundation, system navigation and accessibility, iOS 17 and later.

[Русский](README.ru.md) · [Implementation plan and acceptance gates](PLAN.md) · [HIG checklist](docs/HIG.md) · [Privacy](docs/PRIVACY.md) · [Audio quality](docs/AUDIO_QUALITY.md).

[Releases](https://github.com/decoder-dev/arsound-ios/releases). Each release is published only after exact-commit automated and simulator checks.

Crossound is a new implementation, not a port of SoundCloud's proprietary app or ReVanced Android patches. It plays audio you import from Files. It does not retrieve recordings from online services, alter ads, use private APIs, or claim affiliation or certification. Optional online discovery requests public metadata. The provider-hosted listening sheet opens only after an explicit user action; Audius uses its official individual-track player, Jamendo uses its official page. Crossound does not retrieve recordings or act as a proxy. Public SoundCloud bookmarks, if used, open the original site on an explicit tap.

Source: GPL-3.0-only (see [LICENSE](LICENSE)). Upstream inspiration: Allvoid's Arsound, GPLv3; ReVanced is credited in the upstream project. No upstream Android code, logos, commercial artwork or recordings are bundled.

See [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) and [SoundCloud API Terms](https://developers.soundcloud.com/docs/api/terms-of-use).

## Features

- Files import with local, owned copies; local library, favorites, search, metadata edits and playlists.
- My Wave: finite personalized mix of imported tracks, listening-based ranking, early-skip cooldown,
  exclusion/restore, local history and learning controls; save the wave to a playlist or favorites.
- Managed local storage size (missing files reported separately); inspect the actual local audio format in Edit Track Info.
- Wave can opt in to pasted Yandex Liked playlist metadata, matching local tracks and artist/album similarity; no automatic changes to favorites.
- Guided Yandex import: paste a public link to attempt automatic metadata lookup on your device, then use a compatible TXT/CSV/TSV/JSON file or pasted names if the page does not expose a complete list; match the names to public online catalogs (no locally downloaded tracks required). Review exact/ambiguous/missing/unavailable rows, and explicitly save public provider-page bookmarks. Optional local file matching is separate. Automatic lookup requires a complete public JSON-LD track list; real Yandex availability is not guaranteed. A link without track names can still be saved as a bookmark; no private Yandex API.
- One Music Providers setup in Search and Settings verifies your own Jamendo Client ID and saves it in device-only Keychain. Online search: Automatic source selection (configured Jamendo first, then Audius if needed), Audius public search and weekly charts (anonymous), Jamendo metadata and similar tracks with your own registered developer client ID, ListenBrainz public recommendation playlists by username. Search results remain session-only; explicitly chosen public links may be saved with the user’s own input names (not provider cache). No audio is downloaded, no local listening history is uploaded. See [provider notes](docs/DISCOVERY.md).
- A native mini-player, Now Playing sheet, queue editing, system transport, seek, repeat, shuffle,
  sleep timer, paused restoration and playback interruption handling.
- User-provided plain or timed lyrics (LRC), native appearance preferences, public SoundCloud link
  bookmarks opened externally only by explicit action.
- Native SwiftUI navigation, SF Symbols, Dynamic Type, VoiceOver labels, light/dark,
  English and Russian UI, with a shortcut to iOS per-app language settings.

## Build and test

On macOS, open the included `Arsound.xcodeproj` in compatible Xcode. To regenerate it after changing `project.yml`, use XcodeGen 2.49.1 or later:
```sh
xcodegen generate
open Arsound.xcodeproj
```
Select the Arsound scheme and an iPhone simulator. `swift test` runs the Foundation-only
package tests on macOS/Linux. See the GitHub Actions workflow for unsigned generic iOS builds
and simulator testing. To install on actual hardware requires your own signing identity.

## Release IPA

The `Crossound-iOS-unsigned.ipa` asset is an unsigned device build, not an App Store distribution.
Use your own authorized signing setup before installation. Verify `SHA256SUMS.txt` and
`source-commit.txt`; the release pipeline publishes only after exact-commit CI succeeds.

**Upgrade:** Crossound keeps the previous bundle identifier, application storage directory and snapshot schema. Install with the same signing identity and bundle identifier to retain data. Re-signing under another identifier/identity or removing the old app may create a new container.

### Extra discovery sources (1.1.3)

In Search → Browse Catalogs and Recommendations, choose **Openverse** to search
music metadata by title, artist or genre without an account. Results retain the
creator, source, and reported license; open the Openverse record to verify the
license. This index is not a full streaming catalog and does not participate in
exact playlist matching.

**Radio Browser** searches station directory metadata, optionally filtering to
Russia (the default). Crossound displays only HTTPS origin homepages, not stream
URLs. Community-provided homepages are not independently verified; confirm the
domain before opening. Codec/bitrate are directory labels, not measurements.
**More Music Services** opens official sites for PromoDJ, RealMusic, Zaycev.Net,
Topot, TerraMusic, MuzArtel and SoundCloud. Their catalog APIs are not connected.

References: [Openverse API](https://docs.openverse.org/api/reference/),
[Radio Browser API](https://api.radio-browser.info/howto).

### Safari transfer (1.1.4)

If the public link does not expose a complete list, open the playlist in Safari,
select Share → Crossound, review the rendered artist/title rows, then copy and
paste at the first Crossound playlist import screen. Only rendered links are
supported; virtualized/lazily loaded lists can be incomplete. No account data,
media requests or hidden state are read. The share extension needs to survive
sideload signing. Regenerate the Xcode project with `xcodegen generate --spec project.yml`
to include the extension target.
