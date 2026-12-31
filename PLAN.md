# Arsound for iPhone — implementation plan

Independent native, GPL-3.0 source project inspired by Allvoid/arsound (Android ReVanced patches).
Not SoundCloud's app or an Android patch port. Target iOS/iPadOS 17+, SwiftUI and AVFoundation;
adapt to native system styling in newer iOS. Never acquire protected music, strip advertising,
copy proprietary app assets, expose user credentials or use private service endpoints.
Only user-selected local audio and user-authored/provided lyrics. SoundCloud bookmarks are
ordinary public URLs, opened by the system on explicit tap, never resolved or played by this app.
A service catalogue would require explicit provider permission and verified integration.

## Gates in order

1. **Plan**: upstream feature/rights matrix, Apple's HIG and accessibility requirements,
   source and testing architecture, independent GitHub repo. Freeze interfaces before work.
2. **Foundation**: pure Swift package with persistent tracks, playlists, favorites, queue
   occurrence IDs, search/sort, lyric timing, validated bookmarks; corruption and stale input tests.
3. **Local playback and data**: sandboxed Files import via security-scoped resources,
   AVFoundation metadata/playability validation, atomic JSON persistence, safe deletion,
   AVPlayer, queue commands, remote controls and interruption/route handling.
4. **Native interface**: Library, Playlists, Search, Settings system TabView with NavigationStack,
   mini-player using safeAreaInset, now-playing sheet, semantic colors and SF Symbols,
   system pickers, edit dialogs, no decorative pretend functionality. 44pt controls;
   Dynamic Type, VoiceOver, Reduce Motion, contrast, light/dark, compact iPhone and iPad.
5. **Additional capabilities**: favorites, metadata edit, seek/repeat/shuffle, sleep timer,
   local LRC, link bookmark management. Graceful empty states, errors; no auto-play on launch.
6. **Validation**: pure Swift tests, native XCTest on silent synthetic WAV, XCUITest real user
   journeys and accessibility audit, macOS-hosted simulator CI, generic unsigned Release compile.
   Physical iPhone/VoiceOver/lock screen/network restrictions are separate unverified checks
   unless actually performed. Fix genuine failures, repeat exact commit tests.
7. **Publish**: original source, GPLv3 and upstream attribution, privacy/feature/support notes,
   Xcode project + shared scheme, CI. Do not upload proprietary SoundCloud APK/IPA, tokens,
   protected audio, or release binaries merely because source publication was requested.

## Core interface contract (coordinate all modules)

- Package name/product/module ArsoundCore. Swift 5.9 compatibility, Foundation only; iOS17/macOS13.
- `Track`: Codable, Identifiable, Hashable, Sendable; id UUID, title String, artist String,
  album String?, duration Double, fileName String (safe basename within Media), addedAt Date,
  isFavorite Bool, lyrics String? (user provided); optional artworkFileName String?.
- `Playlist`: Codable/Identifiable/Hashable/Sendable; id UUID, name String, trackIDs [UUID].
- `QueueEntry`: Codable/Identifiable/Hashable/Sendable; id UUID unique occurrence, trackID UUID.
- `RepeatMode`: Codable CaseIterable Sendable .off .all .one.
- `PlaybackQueue`: Codable/Hashable/Sendable; entries [QueueEntry], currentIndex Int?,
  shuffleEnabled Bool, repeatMode RepeatMode. current QueueEntry?, current/next/back, set
  tracks, append, insertNext, select occurrence, remove specific occurrence or tracks,
  shuffle preserving active item. API signatures in Queue.swift owned by agent 8.
- `LibrarySnapshot`: Codable/Equatable/Sendable; schemaVersion Int default 1, tracks [Track],
  playlists [Playlist], queue PlaybackQueue, position Double, bookmarks [SoundCloudBookmark].
- `LibraryRepository`: actor, init(root:URL), load() throws -> LibrarySnapshot,
  save(_ snapshot:LibrarySnapshot) throws, mediaURL(for fileName:String) throws -> URL,
  ensureDirectories() throws. Disk root Application Support/Arsound. Atomic JSON, reject
  malformed paths; do not silently overwrite corrupted data.
- `LocalImporter` iOS-specific: async import URL into repository media; validates audio,
  returns new Track; callers publish after snapshot is saved and clean staged failures.
- `LibraryStore` iOS: observable @MainActor, snapshot, tracks/playlists/bookmarks via snapshot;
  persistent edits and import through store. Owns repository. Shared with PlaybackController.
- `PlaybackController` iOS: @MainActor ObservableObject; queue PlaybackQueue, currentTrack Track?,
  position Double, duration Double, isPlaying Bool, error String?, sleepRemaining;
  play(trackIDs:[UUID], startingAt:Int), toggle(), next(), previous(), seek(to:Double),
  playNext(trackID:UUID), append(trackID:UUID), setRepeat, toggleShuffle, remove occurrence,
  select occurrence, sleep timer. Remote commands routed to same controller.
- `App`: SwiftUI environment objects LibraryStore, PlaybackController.
  Views consume stable interfaces; no direct persistence or network requests.

## Acceptance

- Import multiple user-owned audio files with system picker; invalid/denied/partial imports explain
  outcome, no ghost file or overwrite. After relaunch tracks, lists, favorites, queue restored paused.
- Distinct duplicate queue occurrences; shuffle/repeat/end, select/remove/reorder/seek, stale
  callback after skip doesn't move current position or advance. No background playback until Play.
- Access exact registered public bookmark host only on explicit tap; no network on startup/render.
- Native layout adapts from compact iPhone to iPad; VoiceOver separates artwork/player action
  and play/pause, independent system tab labels, all key controls reachable under largest text.
- Test only generated silence/fictional fixture, no real music. No claim Apple-certified.
- Actual CI and published tree match exact commit; report limitations truthfully.

## Sources
- Allvoid/arsound: https://github.com/Allvoid/arsound
- Upstream license: https://github.com/Allvoid/arsound/blob/main/LICENSE
- Apple HIG: https://developer.apple.com/design/human-interface-guidelines/
- Tab bars: https://developer.apple.com/design/human-interface-guidelines/tab-bars
- Audio: https://developer.apple.com/design/human-interface-guidelines/playing-audio
- Accessibility: https://developer.apple.com/design/human-interface-guidelines/accessibility
- AVPlayer: https://developer.apple.com/documentation/avfoundation/avplayer
- MediaPlayer: https://developer.apple.com/documentation/mediaplayer/becoming-a-now-playable-app
- SoundCloud term boundaries: https://developers.soundcloud.com/docs/api/terms-of-use
- Apple App Review 5.2: https://developer.apple.com/app-store/review/guidelines/#intellectual-property

## Phase 8 — upstream functional behavior (local implementation)

The follow-up prioritizes Arsound's distinctive My Wave, "Not for me",
listening-based seeds and offline-first state rather than copying the
Android SoundCloud patch mechanism. The native iPhone version ranks only
imported recordings. Favorites and actually heard tracks contribute artist
affinity; the newest/least-recently heard eligible tracks diversify ties.
Metadata duplicates by artist/title are suppressed, explicit remix/speed
variants remain. Real playback clocks, not seek positions, qualify after
45 seconds or actual completion of a short recording. Explicit skips within
15 seconds cool off three days; exclusions persist until restored.
A wave replaces the previous queue, avoids repeats, and stops when the
finite local catalog finishes. Manual queue additions/repeat/shuffle convert
it into an ordinary queue. Exclusions affect recommendations, not saved
playlists, favorites, or search. Listening history and learning controls stay
on-device, separate from exclusions. Legacy snapshots decode without migration
or data loss. Native controls use system navigation and user-initiated actions.

The original Android project also changes commercial-service behavior; a
native alternative on-demand SoundCloud service and offline downloads of
API user content require explicit licensing and are not implemented. See
[SoundCloud API Terms](https://developers.soundcloud.com/docs/api/terms-of-use).
