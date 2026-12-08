# Media Streaming Endpoints

Ensemble routes each stream by PMS's decision: original quality with a part key
plays the direct file; otherwise the decision picks direct play/copy (direct
file) or transcode (universal `start.mp3`). Both paths decode incrementally.
Keep both available and scope recovery to the concrete failing load path; never
"disable the universal endpoint" or add provider-wide cooldown switches.

Test with curl before changing streaming code (credentials: `SKILL.md`).

## Transport Isolation

Successful curl proves endpoint reachability and the observed response; it does
not prove Ensemble's URLSession path. For a reported streaming failure:

1. Match the exact source/track, requested quality, server endpoint, network and
   audio route. Establish whether the app used an uncached stream, prefetch,
   playback cache, or installed download. Choose an uncached item without
   clearing unrelated user data; a restart may leave prefetch/cache reuse intact.
2. Compare curl with the app's request/decision and response. For universal
   transcodes, use decision then start with matching parameters and a unique
   session per attempt. Record status, received bytes, first-byte time, decoder
   progress, and first audio separately; keep tokens out of exported evidence.
3. If curl receives audio but the app receives zero bytes, inspect the active
   URLSession configuration/delegate/lifecycle path before changing decoding or
   queue logic. Compare with an existing working loader when applicable. Change
   one session variable at a time and repeat on the same device and route.
4. After a transport change, verify the affected uncached path plus relevant
   background/locked playback using the
   [lifecycle matrix](../testing/references/downloads-and-lifecycle.md#lifecycle-evidence).
   URLSession traffic classification is not proof of audio-session/background
   behavior. Attribute a beta-specific regression only as strongly as the A/B
   evidence supports; do not make one historical configuration failure a
   permanent platform ban.

Keep direct file streams and universal transcode available; scope recovery to
the failing path. Cached playback success does not close an uncached failure.

## Universal Transcode

1. `GET /music/:/transcode/universal/decision` must come first; `start.mp3`
   returns 400 without it. Accept only 200 from the decision.
2. `GET /music/:/transcode/universal/start.mp3` with the same query parameters.

Use a unique session ID (`X-Plex-Session-Identifier`, `session`,
`transcodeSessionId`, all equal) per attempt so concurrent prefetches and
downloads don't collide. Offline downloads call the decision separately.

**Required parameters:**
- `path`: `/library/metadata/{ratingKey}` (URL-encoded)
- `protocol`: `http` (HLS not supported for music on all PMS versions)
- `mediaIndex`: `0`
- `partIndex`: `0`
- `directPlay`: `0` (prevents redirect to raw file URL)
- `directStream`: `1` (streams original codec through PMS pipeline)
- `directStreamAudio`: `1`
- `hasMDE`: `1`
- `X-Plex-Token`: Auth token
- `X-Plex-Client-Identifier`: Unique client ID
- `X-Plex-Session-Identifier`: Session UUID (must match between decision and start)
- `transcodeSessionId`: Same session UUID
- `session`: Same session UUID
- `X-Plex-Product`, `X-Plex-Platform`, `X-Plex-Device`: Client metadata
- `X-Plex-Client-Profile-Extra`: Codec capabilities (declare MP3 as the only transcode target)

**Quality-specific parameters:**
- Original: no bitrate params (uses `directStream=1`)
- High: `musicBitrate=320&audioBitrate=320`
- Medium: `musicBitrate=192&audioBitrate=192`
- Low: `musicBitrate=128&audioBitrate=128`

**Client profile extra (codec declarations):**
```
add-transcode-target-codec(type=musicProfile&context=streaming&protocol=http&audioCodec=mp3)
+add-direct-play-codec(type=musicProfile&context=streaming&audioCodec=aac)
+add-direct-play-codec(type=musicProfile&context=streaming&audioCodec=mp3)
+add-direct-play-codec(type=musicProfile&context=streaming&audioCodec=flac)
+add-direct-play-codec(type=musicProfile&context=streaming&audioCodec=alac)
```

**PMS quirks:**

- AAC is a direct-play codec only, never a transcode target: PMS silently
  produces 0 bytes transcoding high-sample-rate FLAC to AAC. PMS outputs MP3
  regardless of profile or start path.
- `start.mp3` rejects `X-Plex-Client-Profile-Name=generic` (decision accepts it).
- `start.mp3` needs literal `=`, `+`, `(`, `)` inside
  `X-Plex-Client-Profile-Extra`; `URLComponents` encodes `=` as `%3D`. Build
  transcode URLs with `PlexAPIClient.buildTranscodeURL(path:queryItems:)`.
- Universal responses are chunked with no `Content-Length` and no ranges.
  AVPlayer's CFHTTP stack fails on them (-16845 / -1008) and leaves a stale PMS
  session that 400s later requests: never hand AVPlayer a remote transcode URL.
- Transcoded MP3s are VBR without XING/LAME headers, so player-reported
  durations overestimate; trust metadata duration.
- Don't re-add CAF/PCM conversion of downloads: ~10x file size and memory growth.

## Direct File Stream

`GET /library/parts/{partId}/{changestamp}/{filename}` returns `Accept-Ranges:
bytes`, `Content-Length` and 206 for ranges.

## Sonic Similarity

### `GET /library/metadata/{ratingKey}/nearest`
The tracks Plex's sonic analysis places nearest to a track, closest first, each with a `distance` (about 0.14 to
the nearest, 0.34 to the 100th on a 4,000-track library). Used by Smart Shuffle (`PlexAPIClient.getNearestTracks`).

**Parameters:** `limit`, `maxDistance` (Plex Web sends 50 and 0.25; 1.0 returns up to `limit`),
`excludeElements=Media,Image,Guid` halves the response. `includeFields` is ignored.

- Results never leave the track's library section, and a very large `limit` still returns only about a third of a
  section. An unanalysed track returns nothing.
- Needs sonic analysis on the server (Plex Pass). Untested for a non-owner account.
- `GET /library/sections/{id}/computePath?startID=&endID=&count=` (Sonic Adventure) returns a path between two
  tracks; unused.

## Waveform / Loudness Data

### `GET /library/streams/{streamId}/loudness`
Get loudness timeline data for waveform visualization.

**Parameters:**
- `streamId` (required): Audio stream ID from track metadata
- `subsample` (optional): Downsampling factor

**Response:** Array of loudness values over time, suitable for waveform rendering.

**Getting streamId:** Found in track metadata at `Media.Part.Stream[].id` where `streamType=2` (audio).


## Image Transcoding

### `GET /photo/:/transcode`
Transcode/resize images (artwork, thumbnails).

**Parameters:**
- `url` (required): Source image path (relative to server)
- `width` (optional): Desired width in pixels
- `height` (optional): Desired height in pixels
- `minSize` (optional): `1` to scale to fit smaller dimension
- `upscale` (optional): `0` to prevent upscaling beyond original
- `format` (optional): Output format (`jpg`, `png`)
- `quality` (optional): Output quality (0-100)

**URL construction:**
```
{serverURL}/photo/:/transcode?url={encodedPath}&width=300&height=300&X-Plex-Token={token}
```

**Common source paths:**
- Album art: `/library/metadata/{ratingKey}/thumb/{timestamp}`
- Artist art: `/library/metadata/{ratingKey}/thumb/{timestamp}`


## Waveform / Loudness

`GET /library/streams/{streamId}/loudness` (`subsample` optional) returns loudness
over time. `streamId` is `Media.Part.Stream[].id` where `streamType=2`.

## Image Transcoding

`GET /photo/:/transcode?url={encodedPath}&width=&height=` (also `minSize`,
`upscale=0`, `format`, `quality`). Source path:
`/library/metadata/{ratingKey}/thumb/{timestamp}`.
