# iOS integration preflight

This document records a source-level integration check. An offline Swift parser does **not** link Apple frameworks, boot an iPhone, run VoiceOver or play audio. Use the [CI run for the commit being installed](https://github.com/decoder-dev/arsound-ios/actions/workflows/ci.yml) for build and simulator evidence. A passing run on a different commit is not equivalent.

| Boundary | What was checked |
| --- | --- |
| Startup → library → player | `ArsoundApp` shares a `LibraryStore` and `PlaybackController` with the views. Startup loads the library before restoring the selected queue occurrence and position; restoration does not request playback. `LibraryStore` serializes edits; playback checkpoints remove IDs for deleted tracks. |
| Player → local import | Inspection and playback build their AVURLAssets through the same file-only path and [Apple’s `forbidAll` media-reference restriction](https://developer.apple.com/documentation/avfoundation/avassetreferencerestrictions). The output-session error branch assigns `self.error`, not Swift’s implicit `catch` variable. |
| UI → features | Now Playing passes the track ID to Lyrics; cue seeking and playback position use seconds while the parser retains millisecond timings. Settings uses the common bookmark validator before opening a link. The Files picker’s `.lrc` type and the imported type declaration in `Info.plist` agree. |
| Source → Xcode project | `project.yml` sets iOS 17 and defines the app, hosted `ArsoundTests` and `ArsoundUITests`. The shared scheme lists both test bundles, the app depends on the local `ArsoundCore` product, and the privacy manifest is explicitly a resource. The project is generated with XcodeGen, not hand-edited. |
| Project → CI evidence | CI checks out the source SHA, builds a generic unsigned device Release, selects an installed iPhone, then runs the hosted and UI tests. It checks for actual passing cases in both bundles and exported screenshots. A generated project ZIP and result bundle are workflow artifacts, **not an installable IPA**. |

## Reproducible checks on a non-Apple host

```sh
find Arsound ArsoundTests ArsoundUITests Sources Tests -name '*.swift' -print0 \
  | xargs -0 swiftc -frontend -parse -swift-version 5
```

At review time all 25 app, package and test files parsed together. The project and workflow YAML parsed; all six workflow shell steps passed `bash -n`. Python's `plistlib` decoded both app plists, and the asset catalog JSON and opaque 1024 × 1024 PNG header were checked. A synthetic `simctl` inventory verified selection of an eligible iPhone over an iPad and an old iOS runtime. No user audio, account, external playback or signing identity was used for these checks.

For functional evidence, use the separate `swift test` result and the exact-SHA Xcode jobs. For lock-screen commands, interruptions, AV routes, real document providers, spoken VoiceOver, and manual large-text/contrast inspection, follow the [device checklist](HIG-review.md). Tests that have not actually run are not passed gates.
