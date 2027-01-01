# Public online discovery

Online Discovery is an explicit action from Search. There is no automatic broadcast of
local searches to remote services, no account requirement for the local library, and
no remote audio embedded, downloaded or played by the app. Public pages open only on
a user tap; the provider controls availability, authentication, playback and attribution.

| Source | Available features | Setup |
| --- | --- | --- |
| [Audius](https://docs.audius.co/api/) | Public track search, weekly trending metadata; private, unavailable and gated rows are excluded. | Anonymous read API, subject to provider limits. [Terms](https://redirect.audius.co/documents/ApiTerms.pdf), [privacy](https://redirect.audius.co/documents/PrivacyPolicy.pdf). |
| [Jamendo](https://developer.jamendo.com/v3.0/docs) | Track search, weekly popularity, artist attribution, canonical track page. | Bring an application Client ID from [developer portal](https://devportal.jamendo.com/). Follow [API terms](https://devportal.jamendo.com/api_terms_of_use), including non-commercial restrictions. Do not use the example client ID for production. |
| [ListenBrainz](https://listenbrainz.readthedocs.io/en/latest/users/api/) | Read up to three generated public recommendation playlists (25 unique recordings). Search selected recommendation text in available catalogs by explicit follow-up tap. | Public username with generated recommendations. No submission of listening history or token; does not guarantee a matching recording on Audius. |

The app intentionally does not retrieve audio, streaming URLs, or gated content. URLSession uses
ephemeral configuration, no disk cache, cookies or credentials, an HTTPS metadata endpoint
allowlist, no redirects and bounded timeouts/results. Client IDs are session-only, not embedded
in releases, logged or included in the library. Results never become owned local file entries.
The selected provider receives normal network metadata and submitted query information.

Automated tests use synthetic JSON metadata and the existing silent local playback fixture, not
real songs, credentials, or external provider calls. Live metadata verification does not
establish streaming rights, production availability or physical-device behavior.

SoundCloud integration remains pending a separate provider decision; public bookmarks work independently.

## Automatic selection

Each explicit submission tries configured Jamendo first, then Audius only when allowed by
the error policy or no usable result. With no valid Jamendo Client ID, only Audius is queried.
No proxy, region spoofing, unsafe redirects, hidden probes or background retries. An
HTTP refusal is not an empty catalog. One chosen source is shown, preserving attribution.
Jamendo’s official [similar tracks endpoint](https://developer.jamendo.com/v3.0/tracks/similar)
is called only when a user selects a Jamendo result.

### Limited connectivity sample, 1 January 2027

Five Check-Host test nodes in Moscow/St Petersburg and a German control: [Audius API](https://check-host.net/check-report/658b2744kc1c)
returned 403 from all five Russian nodes, 200 in Germany; [Jamendo API](https://check-host.net/check-report/658b283dk140)
returned HTTP 200 on all five without a developer ID (network reachability only, not authorized search);
[ListenBrainz API](https://check-host.net/check-report/658b2944kacd) returned the same expected 404 for a synthetic nonexistent
username in Russia and Germany. These results do not guarantee access from every carrier, playback or
future availability. The local player does not depend on these sites.

### Yandex reference import

The [official help](https://www.yandex.ru/support/music/ru/library) describes public playlist sharing.
No public export API was identified. The app validates canonical playlist/album links offline,
removes approved tracking parameters, and optionally parses a user-provided track list.
It does not fetch Yandex pages, search a private collection, download media or reproduce
the remote track list from the link. Match results only create a local playlist after confirmation.
Explicitly enabled imported liked metadata can personalize the local wave. Missing entries can
be submitted individually to an online search, never uploaded automatically.
