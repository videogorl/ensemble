# Media Streaming Endpoints

## Streaming Strategy: Direct Stream First, Transcode Fallback

Ensemble uses smart routing via `PlexAPIClient.resolveStreamURL()`:

1. **Original quality + stream key** → direct file URL (no decision call). Incremental playback through `AudioPlaybackEngine`.
2. **Non-original quality** → call decision endpoint:
   - `directplay` or `copy` → direct file URL, decoded incrementally
   - `transcode` → universal `start.mp3`, decoded incrementally while writing cache
3. **No stream key** → universal transcode stream (decision call + start.mp3), decoded incrementally while writing cache.

Direct file stream (`/library/parts/...`) returns proper HTTP headers (`Accept-Ranges: bytes`, `Content-Length`, `206 Partial Content`) and is suitable for incremental native decoding.

Current playback uses `PlaybackSource` → `StreamingAudioPipeline` → `StreamingAudioDecoder` → `StreamingPCMBuffer` → `AudioPlaybackEngine`. Network bytes are written through to cache while decoded PCM feeds an `AVAudioSourceNode`; complete cache files remain useful for analysis, replay, and local scheduling.

The previous direct-stream-failure set and universal-endpoint-disable switch were removed in May 2026 because they were not connected to any live failure signal. Keep playback recovery scoped to the concrete failing load path instead of adding provider-wide cooldown switches.

**DO NOT "disable universal endpoint" as a fix for playback failures.** Curl testing has confirmed the universal endpoint returns valid audio data. The "resource unavailable" error is an AVPlayer-specific issue, not a server problem.

**ALWAYS test with curl before making streaming code changes.** Set up credentials as described in `SKILL.md`. If `PLEX_SERVER_URL` is unreachable on Minibar, try the same port on `127.0.0.1`. Otherwise, use Plex resource discovery with `PLEX_PASS_ACCESS_TOKEN` and the returned per-server token.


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

## Universal Transcode Endpoint (Primary — use this)

### Step 1: `GET /music/:/transcode/universal/decision` (REQUIRED)
Warm up the transcode session. **MUST be called before start.mp3** or PMS returns HTTP 400.
Each download should use a unique `X-Plex-Session-Identifier` / `session` / `transcodeSessionId`
so concurrent prefetch downloads do not conflict with each other.
Only accept HTTP 200 from this endpoint — 400 means the session was NOT warmed up.

### Step 2: `GET /music/:/transcode/universal/start.mp3`
Stream the transcoded audio. Uses the same query parameters as the decision call.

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
- `X-Plex-Client-Profile-Extra`: Codec capabilities (see below)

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
**Note:** AAC is a direct-play codec only, NOT a transcode target. PMS silently produces 0-byte output when transcoding high-sample-rate FLAC (96kHz/24-bit) → AAC. MP3 is the only safe transcode output codec.

**Response characteristics (important for AVPlayer):**
```
HTTP/1.1 200 OK
Content-Type: audio/mpeg
Transfer-Encoding: chunked
Accept-Ranges: none
Connection: close
Cache-Control: no-cache
```
- No `Content-Length` header — stream length is unknown upfront
- Chunked encoding — data arrives in chunks
- No range requests supported
- Connection closes after transfer
- These characteristics may cause AVPlayer issues (active investigation)

**curl test pattern:**
```bash
# Uses PLEX_SERVER_URL and PLEX_ACCESS_TOKEN; see Getting Test Credentials in SKILL.md
SESSION_ID="test-$(date +%s)"

# Decision first
curl -s -o /dev/null -w "Decision: %{http_code}\n" \
  "${PLEX_SERVER_URL}/music/:/transcode/universal/decision?path=%2Flibrary%2Fmetadata%2F8785&protocol=http&mediaIndex=0&partIndex=0&directPlay=0&directStream=1&directStreamAudio=1&hasMDE=1&musicBitrate=128&audioBitrate=128&X-Plex-Token=$PLEX_ACCESS_TOKEN&X-Plex-Client-Identifier=curl-test&X-Plex-Session-Identifier=$SESSION_ID&session=$SESSION_ID&X-Plex-Product=Ensemble&X-Plex-Platform=iOS"

# Then stream
curl -s -o /dev/null -w "Stream: %{http_code} Size: %{size_download}\n" \
  "${PLEX_SERVER_URL}/music/:/transcode/universal/start.mp3?path=%2Flibrary%2Fmetadata%2F8785&protocol=http&mediaIndex=0&partIndex=0&directPlay=0&directStream=1&directStreamAudio=1&hasMDE=1&musicBitrate=128&audioBitrate=128&X-Plex-Token=$PLEX_ACCESS_TOKEN&X-Plex-Client-Identifier=curl-test&X-Plex-Session-Identifier=$SESSION_ID&session=$SESSION_ID&X-Plex-Product=Ensemble&X-Plex-Platform=iOS"
```


## Direct File Stream (Used for direct-play and copy decisions)

### `GET /library/parts/{partId}/{changestamp}/{filename}`

Direct audio file URL. Now the **preferred streaming path** when PMS determines no transcoding is needed (directplay/copy decision). Returns proper HTTP headers for native AVPlayer streaming:

```
HTTP/1.1 200 OK
Accept-Ranges: bytes
Content-Length: {fileSize}
Connection: Keep-Alive
```

Supports `206 Partial Content` for byte range requests (verified). AVPlayer can seek and report accurate progress.

Latest live check (May 13, 2026): a ranged direct file request returned `206`, while universal decision and `start.mp3` both returned `200`. Keep both paths valid and route recovery to the concrete failing load path.

**URL construction:**
```
{serverURL}/library/parts/{partId}/{changestamp}/{filename}?X-Plex-Token={token}&X-Plex-Client-Identifier={clientId}
```

Built by `PlexAPIClient.getStreamURL(trackKey:)` using the track's stored `streamURL` (part key).


## Universal Download URL (for offline downloads and genuine transcodes)

Same as the universal stream URL. The decision call IS required before start.mp3 (PMS returns 400
without it). Each download uses a unique session ID so concurrent downloads do not conflict.

- Offline downloads: `PlexAPIClient.getUniversalDownloadURL()` — returns URL for URLSession download task (caller must call decision separately)
- Playback (transcode needed): `PlexAPIClient.resolveStreamURL()` — calls decision and returns a progressive transcode config for incremental decoding
- Playback (smart routing): `PlexAPIClient.resolveStreamURL()` — calls decision, returns `.directStream(URL)`, `.downloadedFile(URL)`, or `.progressiveTranscode(ProgressiveStreamConfig)` based on PMS decision
- Incremental playback streaming: `StreamingAudioPipeline` + `StreamingAudioDecoder` (EnsembleCore) feed decoded PCM into `AudioPlaybackEngine` while writing cache
- Prefetch and completed-file materialization share `StreamingAudioPipeline` with playback: network EOF supplies validated files for SmartMix, while incomplete transfers can be adopted without another request or writer.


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


## Transcode Session Management

```bash
# List active transcode sessions
curl -s "${PLEX_SERVER_URL}/transcode/sessions?X-Plex-Token=${TOKEN}" -H "Accept: application/json"

# Kill a stuck session
curl -s -X DELETE "${PLEX_SERVER_URL}/transcode/sessions/${SESSION_KEY}?X-Plex-Token=${TOKEN}"
```


## RESOLVED: AVPlayer "resource unavailable" / CFHTTP -16845

**Root cause:** AVPlayer's CoreMedia HTTP stack (CFHTTP) cannot handle PMS's chunked transcode response (`Transfer-Encoding: chunked`, no `Content-Length`, `Connection: close`). This causes CFHTTP error -16845, which surfaces as `NSURLErrorResourceUnavailable` (-1008). After the first failure, the stale transcode session on PMS causes subsequent requests to return HTTP 400.

**Fix:** Current playback avoids feeding remote universal transcode URLs to AVPlayer. `resolveStreamURL()` returns a progressive transcode config, then `PlaybackTransportCoordinator` builds a `PlaybackSource` that streams bytes through `StreamingAudioPipeline` / `StreamingAudioDecoder` into `AudioPlaybackEngine` while writing a cache file for later analysis or replay.

**DO NOT revert to giving AVPlayer remote transcode URLs.** The CFHTTP issue is in Apple's CoreMedia framework and cannot be worked around with AVURLAsset options or headers.

**DO NOT re-add CAF conversion.** A previous approach converted downloaded MP3s to uncompressed CAF (PCM) for zero-gap gapless playback. This created ~60MB files per 5-min track (vs ~6MB for MP3), causing linear memory growth on low-RAM devices and 13-second blocking downloads.


## VBR MP3 Duration Overestimate / FigFilePlayer err=-12864

**Root cause:** PMS's universal transcode produces VBR MP3 files without XING/LAME headers. AVPlayer can't determine the true duration or frame layout, causing duration overestimation (e.g., 270s vs actual 195s), FigFilePlayer errors at file boundaries, and broken gapless transitions.

**Current mitigation:** Universal transcodes use the incremental decoding path instead of AVPlayer remote playback. Metadata duration is threaded into `ProgressiveStreamConfig`, then into `PlaybackSource` and playback duration handling, so UI and reporting can cap obviously inflated player durations.

**Key facts:**
- PMS always outputs MP3 regardless of transcode profile or start path (tested AAC-only profile, `start.m4a`, `start` — all return `audio/mpeg`)
- Frame count duration matches Plex metadata: 195.81s vs 195.78s (previously AVPlayer reported 270.29s)
- `effectiveDuration()` caps AVPlayer's duration to metadata when >10% over, as a safety net
- Metadata duration is threaded from `Track.duration` through `SyncCoordinator` → `PlexConnector` → `PlexAPIClient.makeStreamDecision()` → `ProgressiveStreamConfig`


## CRITICAL: PMS start.mp3 is sensitive to query params and URL encoding

Two issues cause `start.mp3` to return **400 Bad Request** while `decision` returns 200:

1. **`X-Plex-Client-Profile-Name=generic`** — DO NOT include this query parameter. The decision endpoint tolerates it, but start.mp3 rejects it with 400.

2. **URLComponents `%3D` encoding** — Swift's `URLComponents` encodes `=` as `%3D` inside query parameter values. PMS's start.mp3 requires literal `=` inside `X-Plex-Client-Profile-Extra`. **Use `PlexAPIClient.buildTranscodeURL(path:queryItems:)`** instead, which uses `addingPercentEncoding(withAllowedCharacters:)` with `urlQueryAllowed` minus `&` — this keeps `=`, `+`, `(`, `)` literal as PMS requires while properly encoding non-ASCII characters (critical for iOS 15 URL parser compatibility).
