# Audio quality: what Arsound can actually tell you

**For a file you own**, open the track’s **… → Edit Track Info → Audio Format**.
Arsound reads the imported copy on your iPhone. The extension is not the codec: an
`.m4a` container, for example, can contain either AAC or ALAC. Importing copies the
audio bytes; it does not transcode the file or add detail that was missing at the source.

| Shown in the app | Meaning |
|---|---|
| Codec | Encoding from the first audio track’s first format description. Unrecognized formats show their four-character code or numeric identifier. |
| Sample rate · channels | Encoded samples per second and channels for that format, **not** an audio-session or headphone measurement. |
| Bit depth | Shown only for linear PCM when its stream description reports this value. |
| Estimated bitrate | AVFoundation’s estimate for the audio track, expressed in decimal kbit/s. Variable bitrate may change within a recording; missing or zero estimates are not shown. |

This inspection runs on demand, without playing the file, sending it to a service or
storing a guessed quality rating. A missing or unreadable copy does not prevent editing
the track’s title. These properties describe the file, not its mastering history or the
signal delivered through a particular Bluetooth connection or DAC. A FLAC made from an
MP3 is still missing what the MP3 removed; a larger number is not a reason to prefer a
wrong recording or mix.

Apple references: [asynchronous media property loading](https://developer.apple.com/documentation/avfoundation/loading-media-data-asynchronously),
[format descriptions](https://developer.apple.com/documentation/avfoundation/avpartialasyncproperty/formatdescriptions),
[estimated data rate](https://developer.apple.com/documentation/avfoundation/avpartialasyncproperty/estimateddatarate).

## What providers publish

Checked **2027-01-01**. These are service specifications, **not measurements** of
a specific track, account or region. Discovery/imported playlists describe recordings;
they do not transfer the provider’s audio into Arsound. On a provider page the service,
listener’s account and settings determine which rendition is actually delivered.

| Provider | Documented format or limit | What it means for a listener |
|---|---|---|
| [Audius](https://help.audius.co/product/supported-files) | The service documents streaming at **320 kbit/s, 48 kHz**, available without a subscription. | This is not a lossless stream. An original lossless download is a separate option only if the artist enabled it. |
| [Jamendo](https://developer.jamendo.com/v3.0/tracks) | The tracks API lists a default MP3 at **96 kbit/s** (`mp31`), variable-bitrate MP3 (`mp32`), Ogg and FLAC. | These are API options, not a guarantee of FLAC for each title or a claim about what the website is playing. Arsound uses discovery metadata, not media URLs. |
| Yandex Music · [player settings](https://yandex.ru/support/music/ru/listening-and-settings/player-functions) · [Plus terms](https://yandex.ru/legal/yandex_plus_privilege_list/ru/) | «Превосходное» can select FLAC for eligible tracks with Plus; alternatives include AAC **256 kbit/s** and MP3 **320 kbit/s**. «Оптимальное» uses AAC **192 kbit/s** and «Экономичное» uses HE-AAC **64 kbit/s**. | A shared «Мне нравится» link is a playlist reference, not a lossless file or a Plus subscription. There is no Yandex bitrate to inherit when matching a playlist entry to an imported file. |
| [ListenBrainz](https://listenbrainz.readthedocs.io/en/latest/users/api/) | The integration reads public recommendation playlist metadata, not encoded audio. | No bitrate, sample rate or audio-quality rank applies. |
| [SoundCloud](https://help.soundcloud.com/hc/en-us/articles/53385714099611-Audio-Streaming-Formats) (comparison) | SoundCloud documents AAC at **96/160 kbit/s** for free listeners and up to **256 kbit/s** with Go+, depending on the upload. Some legacy tracks are still MP3. | A high-quality source upload does not guarantee a high-quality stream for every listener. This comparison does not imply a native SoundCloud player in Arsound. |

**Practical choice:** Prefer an exact local match for offline playback. For an online
discovery result, choose the right recording and an accessible official page rather
than ranking different services by a nominal bitrate. Select the quality in the
provider’s own player. Arsound cannot certify a third-party stream as lossless or
improve a low-bitrate source by converting it.
