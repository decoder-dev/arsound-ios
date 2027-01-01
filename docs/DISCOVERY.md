# Public online discovery

Online Discovery is an explicit action from Search. There is no automatic broadcast of
local searches to remote services, no account requirement for the local library, and
no remote audio stored or proxied by the app. The individual provider-controlled listening screen
opens only on explicit user action. The service controls availability, authentication, playback
and attribution. Crossound never obtains audio URLs.

| Source | Available features | Setup |
| --- | --- | --- |
| [Audius](https://docs.audius.co/api/) | Public track search, weekly trending metadata; private, unavailable and gated rows are excluded. | Anonymous read API, subject to provider limits. [Terms](https://redirect.audius.co/documents/ApiTerms.pdf), [privacy](https://redirect.audius.co/documents/PrivacyPolicy.pdf). |
| [Jamendo](https://developer.jamendo.com/v3.0/docs) | Track search, weekly popularity, artist attribution, canonical track page. | Bring an application Client ID from [developer portal](https://devportal.jamendo.com/). Follow [API terms](https://devportal.jamendo.com/api_terms_of_use), including non-commercial restrictions. Do not use the example client ID for production. |
| [ListenBrainz](https://listenbrainz.readthedocs.io/en/latest/users/api/) | Read up to three generated public recommendation playlists (25 unique recordings). Search selected recommendation text in available catalogs by explicit follow-up tap. | Public username with generated recommendations. No submission of listening history or token; does not guarantee a matching recording on Audius. |

The app intentionally does not retrieve audio, streaming URLs, or gated content. URLSession uses
ephemeral configuration, no disk cache, cookies or credentials, an HTTPS metadata endpoint
allowlist, no redirects and bounded timeouts/results. Client IDs are explicitly verified then optionally retained in the device-only Keychain, not embedded
in releases, logged or included in the library. Results never become owned local file entries.
API results are not cached across sessions. A user-confirmed public page bookmark with the
user’s own input artist/title is saved deliberately, not as provider result metadata or raw JSON.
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

### Connect a catalog

Open Search → Music Providers (also in Settings or a Jamendo catalog or matching screen). Paste your own registered **Client ID**, not a Client Secret, and choose Check and Save. One read-only Jamendo charts request verifies the identifier. A valid ID is stored in device-only Keychain; neither the ID nor the check result is stored in playlists, source, release binaries or defaults. Checking can be repeated or the identifier removed. The check is not a guarantee of regional availability, actual provider audio playback, or a specific track. Search Online uses configured Jamendo first and then Audius if needed. No-results and access/credential failures remain distinct. If a valid similar-tracks request is empty, the user may explicitly search the artist instead.

### Guided Yandex metadata import and catalog matching

1. Playlists → Import from Yandex Music. Paste a public playlist or album link, including the modern Liked permalink. Only known tracking parameters are discarded.
2. Crossound immediately makes one anonymous HTTPS GET of the canonical public page on your device (no redirects, cookies, credentials, scripts, media, or proxy). It reads only standard public JSON-LD MusicPlaylist/MusicAlbum metadata when an explicit track count agrees with every artist/title row. The decoded page is capped at 32 MiB (8 MiB per JSON-LD script); unrelated large scripts are ignored without decoding their contents. The network reader uses bounded chunks and cancellation. The older 4 MiB cap was reproduced on a real iPhone; the larger-page regression is checked using synthetic metadata, not proof of actual successful Yandex import. HTTP errors, regional blocks, missing or incomplete public lists are reported, never presented as successful import. The example shared Liked link returned an HTTP 200 regional-block page, not a track list; only the denial and synthetic standard metadata fixtures have been verified, not real Yandex automatic import. If needed, select a compatible UTF-8 track-list document (TXT: artist — title; CSV/TSV: explicit artist/title column headers, English or Russian; JSON: explicit array of artist/title objects or a tracks wrapper) or paste the names. The parser bounds sources to 2 MiB, 1000 input rows and selected metadata to 256 KiB. It rejects ambiguous columns and malformed files rather than partially and silently importing. It does not import ZIP archives, accounts, history, credentials or audio.
3. Review the names and explicitly match them to available public providers. Artist and title must both match with whitespace, Unicode composition and case normalization; punctuation, accents, е/ё and recording versions remain distinct. Multiple exact candidates require review; missing results are distinct from refused, rate-limited or unavailable catalogs. Sequential requests are paced; no automatic retry after denial/limits. Save reviewed provider links, regardless of whether local audio exists. A separately labeled option matches on-device files.
4. Saved imports can be reopened and updated; link-only saves no track names. Reopening does not call APIs automatically; saved links are not proof that a recording is still available. Audius/Jamendo providers control listening. No automatic download or online playback queue.

The [official Yandex Music help](https://yandex.ru/support/music/ru/collection/sync-and-transfer) documents sharing a link, not an outward export API. The [Yandex ID data export guide](https://yandex.ru/support/id/ru/data#download-data) describes per-service archive requests; choose Music only and unpack on your own device. The actual archive schema and coverage of Liked tracks were **not verified**. Select a compatible metadata document only. Never share the archive password or full personal-data export. An existing CSV export from another authorized tool with explicit artist/title columns may also work; this is not a requirement to use or pay for any third-party tool.

Explicitly enabled imported liked metadata can personalize the local wave and seed online discovery. No listening history is sent; only explicitly submitted searches or the disclosed reviewed track names in a matching run go to the selected catalog(s).
