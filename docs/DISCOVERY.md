# Public online discovery

Online Discovery is an explicit action from Search. There is no automatic broadcast of
local searches to remote services, no account requirement for the local library, and
no remote audio embedded, downloaded or played by the app. Public pages open only on
a user tap; the provider controls availability, authentication, playback and attribution.

| Source | Available features | Setup |
| --- | --- | --- |
| [Audius](https://docs.audius.co/api/) | Public track search, weekly trending metadata; private, unavailable and gated rows are excluded. | Anonymous read API, subject to provider limits. [Terms](https://redirect.audius.co/documents/ApiTerms.pdf), [privacy](https://redirect.audius.co/documents/PrivacyPolicy.pdf). |
| [Jamendo](https://developer.jamendo.com/v3.0/docs) | Track search, weekly popularity, artist attribution, canonical track page. | Bring an application Client ID from [developer portal](https://devportal.jamendo.com/). Follow [API terms](https://devportal.jamendo.com/api_terms_of_use), including non-commercial restrictions. Do not use the example client ID for production. |
| [ListenBrainz](https://listenbrainz.readthedocs.io/en/latest/users/api/) | Read up to three generated public recommendation playlists (25 unique recordings). Search selected recommendation text on Audius by explicit follow-up tap. | Public username with generated recommendations. No submission of listening history or token; does not guarantee a matching recording on Audius. |

The app intentionally does not retrieve audio, streaming URLs, or gated content. URLSession uses
ephemeral configuration, no disk cache, cookies or credentials, an HTTPS metadata endpoint
allowlist, no redirects and bounded timeouts/results. Client IDs are session-only, not embedded
in releases, logged or included in the library. Results never become owned local file entries.
The selected provider receives normal network metadata and submitted query information.

Automated tests use synthetic JSON metadata and the existing silent local playback fixture, not
real songs, credentials, or external provider calls. Live metadata verification does not
establish streaming rights, production availability or physical-device behavior.

SoundCloud integration remains pending a separate provider decision; public bookmarks work independently.
