# Crossound listening architecture

Crossound by decoder-dev has an independent native SwiftUI library, playlists, imported
likes, discovery and local AVFoundation playback. A user-selected provider page is
an online link, not a local audio file. The online matching flow does not require
downloaded tracks. It does not promise that two equal names identify the same recording.

| Provider | Crossound integration | Required access and limitations |
| --- | --- | --- |
| Audius | Public search and individual official hosted player in a system browser sheet | Subject to creator permissions, region, account requirements and [API terms](https://redirect.audius.co/documents/ApiTerms.pdf). [Official generated embed](https://github.com/AudiusProject/apps/blob/main/packages/web/src/components/embed-modal/EmbedModal.tsx) uses a canonical page permalink, no audio URL or auto-play. |
| Jamendo | Public search, similar tracks, official track page | Registered application Client ID and [non-commercial API terms](https://devportal.jamendo.com/api_terms_of_use); track-specific licenses. Mobile embedded player rights not established. |
| ListenBrainz | Public recommendation metadata | Not an audio source; no local history upload. |
| SoundCloud | Saved official pages | API request pending; [terms](https://developers.soundcloud.com/docs/api/terms-of-use/) require explicit licensing for an alternative on-demand aggregator. No API playback implemented. |
| Apple Music | Possible separate authorized MusicKit connector (not implemented) | [MusicKit](https://developer.apple.com/musickit/) requires explicit account permission, capability/signing and for catalog playback an eligible subscription. |

The provider-controlled page handles its own playback, access, audio quality and
controls. Crossound does not inject JS, obtain media streams, proxy requests, download
protected audio, implement ad skipping, or join different providers into an unattended
streaming queue. Local playback and provider sessions remain separate.

An actual independent multi-provider streaming service would require rights for the
intended territory and use, each relevant provider's agreement, an authorized playback
integration or backend, network availability and physical-device validation. This is
not established by a metadata API or successful simulator tests. Apple’s [App Review
Guidelines](https://developer.apple.com/app-store/review/guidelines/) require authorization
for third-party services. No App Store approval, Russian mobile playback or actual provider
audio quality is claimed. Test fixtures never request external audio.
