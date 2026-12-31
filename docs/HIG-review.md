# iPhone interface review

This is a review of the SwiftUI source and color assets, not an Apple certification, device test, or screenshot review. The [implementation checklist](HIG.md) tracks the broader verification gates. Simulator logs, screenshots and hardware checks must be reported separately and tied to the build that produced them.

## Design decisions checked in source

| Journey | What to look for in the app | Where it is implemented |
| --- | --- | --- |
| First launch | Four stable destinations: Library, Playlists, Search and Settings. Import is an action in the library, not a tab. An empty library offers Files import; an unreadable library instead explains the error and offers Retry. | `RootView`, `LibraryView`, `AppStartup` |
| Listen while navigating | Choosing a track opens neither a new tab nor a full-screen takeover. The mini-player has separate buttons to open the player and pause/resume; it occupies a bottom safe-area inset inside each tab rather than sitting over the list. Dismissing Now Playing returns to the previous destination. | `RootView.tab`, `MiniPlayer`, `NowPlayingView` |
| Navigate the player without sight | Track title/artist, selected queue occurrence, shuffle/repeat values and playback position have non-color or spoken equivalents. The timeline is one adjustable element; its VoiceOver actions seek by 15 seconds. Artwork is decorative in track context. | `PlayerTimeline`, `ModeGlyph`, `QueueView`, `TrackRow` |
| Manage a collection | Search includes title, artist and album; an empty search offers recent additions and an unmatched search has a dedicated state. Playlist removal does not delete the underlying recording. Library deletion names the item and says that the original remains in Files. | `LibraryViews.swift`, `PlaylistViews.swift`, `TrackRow.swift` |
| Change or cancel an edit | Track/playlist fields have an explicit Save; blank names cannot be saved. If the editor has a dirty draft, a swipe cannot silently discard it and Cancel offers a separate discard decision. | `TrackMetadataEditor`, `PlaylistNameEditor` |
| Seek and reorder | Moving queue entries acts on occurrence IDs, including duplicate tracks. The current item has an explicit selected trait and a non-color glyph. Move up, Move down and Remove are also available as VoiceOver actions. | `QueueView`, `PlayerTimeline` |
| Read timed lyrics | Plain user text stays literal. A synchronized line has a spoken timestamp and selected state; seeking is available only for the displayed track. The follow control remains reachable while the list scrolls. Automatic scrolling stops with VoiceOver and avoids animation with Reduce Motion. Dirty lyrics drafts require explicit discard. | `LyricsView`, `TimedLyricsView`, `LyricsEditor` |
| Public bookmarks | Saved URLs are visible, validated again on explicit Open, and never presented as native playback. The bookmark editor has a Save action and a discard confirmation for dirty drafts. | `SettingsView`, `PublicBookmarksView`, `BookmarkEditor` |
| Large text or reduced transparency | The player scrolls, transport controls reflow and library rows allow larger titles to wrap. The mini-player drops redundant artwork at accessibility sizes and switches from material to a solid system background when transparency is reduced. | `MiniPlayer`, `NowPlayingView`, `TrackRow` |

### Contrast: measured values, not rendered UI

Calculations use the sRGB channels in the two color sets, linearized before computing relative luminance and the contrast ratio `(lighter + 0.05) / (darker + 0.05)`. White text on the dedicated ActionFill asset gives **6.65:1** in light appearance, **5.75:1** in dark appearance, and **9.67:1 / 8.12:1** in the respective increased-contrast variants. Dark-mode AccentColor is deliberately brighter for stand-alone accent text and icons: white over it is only **1.93:1**. The filled Import/Create/Add call-to-action buttons therefore use `arsoundPrimaryAction()`, not the global tint as a filled background. These ratios cover those color pairs only, not system materials, selection or disabled states.

### Localization checks

English source literals are the development-language fallback. The [Russian resource](../Arsound/Resources/ru.lproj/Localizable.strings) localizes UI labels, VoiceOver hints and app-authored errors, not filenames, URLs, track tags, playlist names or lyric text. On macOS, validate the resource with `plutil -lint Arsound/Resources/ru.lproj/Localizable.strings`. The [UI test suite](../ArsoundUITests/ArsoundUITests.swift) includes `testRussianLocalizationUsesNativeTabAndImportLabels`, which launches in Russian and checks the tab titles and import button. The presence of that test is not a recorded run.

## Acceptance checks still requiring a rendered iPhone app

| Configuration | Procedure and pass condition |
| --- | --- |
| Compact iPhone; portrait and landscape | With a long title playing, scroll to the final library row; its menu, mini-player and tab bar must each remain independently tappable. Open Queue from Now Playing, dismiss one sheet at a time, and confirm the same tab, navigation depth and search query return. |
| Largest accessibility text; Russian app language | Use a long title, artist and playlist name. Check the final controls after scrolling, playback/queue/timer labels, empty-state buttons and the metadata editor with the keyboard open. Nothing essential should overlap or be reachable only by reducing text size. Keep user-entered names/lyrics and exact URLs unchanged. |
| VoiceOver, device language set to Russian | Navigate from the library to a row menu, player, adjustable position and queue; test the rotor move actions on **two occurrences of the same track**. Confirm that the current occurrence, shuffle and repeat are announced; seek increases and decreases; the sheet dismissal restores useful focus. |
| Light, dark and increased contrast; Reduce Transparency/Motion | Check primary-action labels in actual controls, selected tab, secondary metadata and timeline. Toggle shuffle/repeat: recognizing the state must not require color. Confirm controls remain visible after opening/closing a sheet with Reduce Motion on. |
| Files, permission/error recovery, app backgrounding | On a physical iPhone, cancel the picker (no error); import a user-owned local audio file; try an invalid file (readable notice). Lock/unlock, pause on headphones, handle an interruption, relaunch without auto-playing and verify persistence. Simulator results do not prove this flow on hardware. |

Record device/simulator, OS build, locale, accessibility settings, commit, test run and any unverified steps alongside evidence. [Apple’s accessibility testing guide](https://developer.apple.com/documentation/accessibility/performing-accessibility-testing-for-your-app) distinguishes completing real tasks with assistive technologies from the [automated screen audit](https://developer.apple.com/documentation/accessibility/performing-accessibility-audits-for-your-app). The review also uses Apple’s guidance on [tabs](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [sheets](https://developer.apple.com/design/human-interface-guidelines/sheets), [color](https://developer.apple.com/design/human-interface-guidelines/color) and [typography](https://developer.apple.com/design/human-interface-guidelines/typography).

## Simulator audit iteration 1

The first exact iPhone 17/iOS 26.5 run built the Release app, passed all 31
portable tests and all 10 native data/playback tests; 3 of 6 UI cases passed.
Apple's unfiltered audit flagged clipped Favorites at the largest text size,
the empty-library explanation's contrast, and text detection on the Now
Playing timeline. The app screenshots confirmed that the initial dark test
was actually light. This iteration removes the icon from the extra-large
Favorites layout, gives the explanation a full-contrast body style, exposes
the elapsed/remaining time to accessibility, and launches the dark test
through the same isolated appearance preference used by Settings. No audit
type is disabled. The Files and queue/relaunch steps now run before their
audits, and audit issues are logged with the detected node where available.

These corrections are subject to the next exact CI run, not declared green.

## Simulator audit iteration 2

The follow-up exact run again built the Release app, passed all 31 portable
and 10 native tests, and completed the Files cancellation, queue and paused
relaunch interactions before auditing. The dark AX5 library now genuinely
renders dark, Favorites fits and its audit passed. Russian localization,
playlist creation and search also passed. Two audit cases remained: the
system empty-state layout constrained Dynamic Type, and the player toolbar
Close text plus timeline accessibility labels did not fit the tested
content size. Replaced the empty state with a naturally growing native
SwiftUI scroll layout, with a large text-first import action, and added
a dedicated largest-text empty-library UI test. The player uses a labeled
close icon, exposes each visible clock as its own literal accessibility
text with a description, and stacks the clocks and secondary controls
at accessibility sizes. The unfiltered audits are still enabled.

## Simulator audit iteration 3

The exact third run passed 31 portable and 10 native tests plus 6 of 7 UI
journeys; the empty library (standard and AX5), real dark AX5, search,
playlist and Russian localization audits/journeys succeeded. The only
remaining issue was Dynamic Type for the Menu's internal Timer label.
The screenshots confirmed the native timer looked correct at standard size,
but the AX5 empty CTA initially sat partly under the floating tab bar.
This revision uses a regular scalable SwiftUI timer button with a native
confirmation dialog, verifies activating and disabling the timer in a real
UI journey, removes decorative artwork at AX sizes and verifies that the
entire import action can scroll above the tab bar. All audit types remain
enabled. Further exact CI and screenshot review are required.

## Simulator audit iteration 4

The fourth exact build and 47 of 48 tests passed. The new timer journey
successfully selected 15 minutes, displayed the countdown and stopped it.
The largest-text import action now completely clears the floating tab bar,
confirmed by both frame assertion and real screenshot. The lone audit issue
still identified the Timer text in an 84-point grid cell; replacing Menu
alone was not enough. This change replaces that four-slot adaptive grid with
three evenly spaced scalable controls, using icon-over-label at regular
sizes and a flexible vertical list at large sizes. The visible timer label
stays constant and receives a contextual hint instead of a different label;
the active countdown remains visible and announced as the button's value.
No accessibility audit filters are introduced.

## My Wave initial acceptance

The exact a6dae81354edf18e560e18603eb96bc3688f3453 run (#53044683843)
passed 37 portable tests, 11 hosted and 8 UI tests (56/56), the generic
unsigned Release build and all existing unfiltered system audits. The
12 actual iPhone 17/iOS 26.5 screenshots show the fifth tab in English
and Russian, My Wave and its live queue, the exclusion restore view,
both appearances and unobscured AX5 import. Follow-up acceptance includes
batch favorites, save-as-playlist, local storage bytes/missing files,
learning/clear privacy behavior and an unfiltered largest-text Wave audit.
