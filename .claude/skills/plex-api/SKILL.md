---
name: plex-api
description: "Plex Media Server API reference. Load when implementing or debugging Plex API integration."
---

# Plex Media Server API Reference

Based on Plex Media Server OpenAPI spec v1.2.0. Full spec: [openapi.json](openapi.json)

## Sub-Documents

Load the relevant document(s) based on what you're implementing:

| Document | Load when... |
|----------|--------------|
| [library-sync.md](library-sync.md) | Fetching library sections, artists, albums, tracks; incremental sync with timestamps |
| [playlists.md](playlists.md) | Creating, editing, deleting playlists; adding/removing/reordering items |
| [play-queues.md](play-queues.md) | Creating play queues for playback; shuffle, add next, queue management |
| [playback-tracking.md](playback-tracking.md) | Timeline reporting, scrobbling, rating items |
| [hubs-search.md](hubs-search.md) | Fetching hubs (recently added, etc.); search across library |
| [media-streaming.md](media-streaming.md) | Audio streaming URLs, image transcoding, loudness/waveform data |


## Common Headers

All requests require these headers:

| Header | Required | Description |
|--------|----------|-------------|
| `X-Plex-Token` | Yes | Auth token from plex.tv OAuth |
| `X-Plex-Client-Identifier` | Yes | Unique client ID |
| `X-Plex-Product` | No | Client name (e.g., `Ensemble`) |
| `X-Plex-Version` | No | Client version |
| `X-Plex-Platform` | No | Platform (e.g., `iOS`) |

Request JSON via `Accept: application/json` header. Default response is XML.


## Common Item Types

| Type | Value |
|------|-------|
| Artist | 8 |
| Album | 9 |
| Track | 10 |
| Playlist | 15 |


## URI Formats

```
# Single item
library://{libraryUUID}/item//library/metadata/{ratingKey}

# Directory contents
library://{libraryUUID}/directory//library/metadata/{ratingKey}/children

# All leaves (all tracks under artist/album)
library://{libraryUUID}/directory//library/metadata/{ratingKey}/allLeaves
```


## Library Section Keys

Section keys are per-server integers: the same key names different libraries on
different servers of one account. Always match server ID and library key together.


## CRITICAL: Test Endpoints with curl FIRST

**Before changing streaming or playback code, test the exact PMS endpoint with curl.**

### Known Streaming Facts (observed 2026-05-13 on Minibar's PMS)

- Universal transcode and direct file streams (`/library/parts/...`, ranged 206)
  are both valid paths. Never disable either as a fix.
- The decision endpoint must be called before `start.mp3` (400 without it).
- The decision endpoint rejects `X-Plex-Platform=macOS` (400); transcode calls
  send `iOS` while general headers report the real platform.
- Universal responses are chunked with `Accept-Ranges: none` and no `Content-Length`.
- Concurrent transcode sessions work; no cookies needed.

### Getting Test Credentials

Set `PLEX_SERVER_URL` and `PLEX_ACCESS_TOKEN` at runtime from 1Password (`op run`
or `op read`) or T3's `request_secret`; never print, log or save a token. Don't
read `.env`: Claude's permission rules block it. If the saved URL times out on
Minibar, try the same port on `127.0.0.1`; otherwise discover connections with
`https://plex.tv/api/v2/resources` and use each server's own `accessToken`.

### Testing Transcode Endpoints

The universal transcode endpoint requires a specific call sequence:

```bash
# Uses PLEX_SERVER_URL and PLEX_ACCESS_TOKEN; see Getting Test Credentials in SKILL.md
SESSION=$(python3 -c "import uuid; print(uuid.uuid4())")
CLIENT="test-$(date +%s)"
PROFILE="add-transcode-target-codec(type%3DmusicProfile%26context%3Dstreaming%26protocol%3Dhttp%26audioCodec%3Daac)%2Badd-transcode-target-codec(type%3DmusicProfile%26context%3Dstreaming%26protocol%3Dhttp%26audioCodec%3Dmp3)"

# Step 1: Call decision endpoint FIRST (required to warm up session)
curl -s -k "${PLEX_SERVER_URL}/music/:/transcode/universal/decision?path=/library/metadata/${RATING_KEY}&protocol=http&mediaIndex=0&partIndex=0&directPlay=0&directStream=1&directStreamAudio=1&hasMDE=1&musicBitrate=128&audioBitrate=128&X-Plex-Token=${PLEX_ACCESS_TOKEN}&X-Plex-Client-Identifier=${CLIENT}&X-Plex-Session-Identifier=${SESSION}&session=${SESSION}&X-Plex-Product=Ensemble&X-Plex-Platform=iOS&X-Plex-Client-Profile-Extra=${PROFILE}" -H "Accept: application/json"

# Step 2: Now call start.mp3 (will return 400 without step 1!)
curl -s -k -o /dev/null -w "HTTP %{http_code}, Size: %{size_download} bytes\n" \
  "${PLEX_SERVER_URL}/music/:/transcode/universal/start.mp3?path=/library/metadata/${RATING_KEY}&protocol=http&mediaIndex=0&partIndex=0&directPlay=0&directStream=1&directStreamAudio=1&hasMDE=1&musicBitrate=128&audioBitrate=128&X-Plex-Token=${PLEX_ACCESS_TOKEN}&X-Plex-Client-Identifier=${CLIENT}&X-Plex-Session-Identifier=${SESSION}&session=${SESSION}&X-Plex-Product=Ensemble&X-Plex-Platform=iOS&X-Plex-Client-Profile-Extra=${PROFILE}"
```

### What to Document After Testing

After successfully testing an endpoint, note in commit messages or code comments:
- Required parameters that aren't obvious
- Call sequences (e.g., "decision before start")
- Error conditions discovered (e.g., "400 without Profile-Extra")
- Response format quirks


## Quick Reference

| Action | Endpoint | Method |
|--------|----------|--------|
| Get server info | `/` | GET |
| Get server identity | `/identity` | GET |
| List library sections | `/library/sections/all` | GET |
| Get section items | `/library/sections/{id}/all` | GET |
| Get item metadata | `/library/metadata/{id}` | GET |
| List playlists | `/playlists` | GET |
| Create play queue | `/playQueues` | POST |
| Report playback | `/:/timeline` | POST |
| Mark played | `/:/scrobble` | PUT |
| Transcode decision | `/music/:/transcode/universal/decision` | GET |
| Transcode stream | `/music/:/transcode/universal/start.mp3` | GET |
| List transcode sessions | `/transcode/sessions` | GET |
| Kill transcode session | `/transcode/sessions/{key}` | DELETE |
