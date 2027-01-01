# Privacy and data

Arsound iOS is a local music player. It does not require an account, collect analytics,
advertising identifiers, passwords, phone numbers, or user contacts. It has no application
server and makes no service audio or media-file requests. Imports are initiated by the user through
the system Files picker. The app copies selected audio into its own container and
stores local metadata, playlists, position/queue, favorites, and optional user-provided
lyrics.

The user can delete an imported track within the app; only the app-owned copy and its
references are affected. Originals selected through Files remain untouched. Uninstalling
the app removes its container subject to normal iOS backup and restore behavior.
The app doesn't delete files not created by it.

An optional public SoundCloud bookmark is stored locally. It opens externally only when
the user explicitly taps it. The system browser or installed SoundCloud app then handles
that request under its own privacy and network policies. Arsound iOS does not resolve,
stream, cache, download, or collect credentials from a SoundCloud link.

Optional Online Discovery sends only deliberately submitted search text or public ListenBrainz username
to its selected API; a Jamendo developer Client ID is sent only to Jamendo when requested
and is held in memory, not persisted. Searches do not send local library files, account
passwords, listening history or playback telemetry. Results are held in memory during the
session and not added to playlists, storage or offline caches. The selected provider receives
normal network request metadata, such as IP address, under its own policy. Opening a result
leaves Arsound and the provider controls playback and access.

No third-party copyrighted recordings are included. Automated playback tests create a
short WAV of PCM zeros (silence) and fictional metadata locally. No network is needed for
normal audio playback or tests.

This documentation describes the implemented application code; an App Store privacy
declaration would need a separate review of the final distribution and dependencies.

Yandex references contain only a user-provided canonical link, name and optional pasted metadata.
Known share tracking parameters are discarded; no page or private account is fetched. Matching and
opt-in imported-liked recommendation signals stay on the device. Only explicit search submissions
send selected text to the configured catalog(s). Automatic source fallback sends the same submitted
query to another configured provider only when appropriate and never sends another provider’s ID.
