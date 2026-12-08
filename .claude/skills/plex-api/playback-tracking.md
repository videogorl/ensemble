# Playback Tracking Endpoints

## Timeline Reporting

### `POST /:/timeline`
Report playback progress. Call periodically during playback (e.g., every 10 seconds).

**Parameters:**
- `ratingKey` (required): Item's rating key
- `key` (optional): Details key (e.g., `/library/metadata/123`)
- `state` (required): `playing`, `paused`, or `stopped`
- `time` (required): Current position in milliseconds
- `duration` (required): Total duration in milliseconds
- `playQueueItemID` (optional): Play queue item ID if using queues
- `continuing` (optional): `1` if playback will continue after stop


## Scrobbling

### `PUT /:/scrobble`
Mark item as played. Typically called at 90% completion.

**Parameters:**
- `identifier` (required): Media provider ID (use `com.plexapp.plugins.library`)
- `key` (required): Rating key of item

---

### `PUT /:/unscrobble`
Mark item as unplayed.

**Parameters:**
- `identifier` (required): Media provider ID
- `key` (required): Rating key


## Rating

### `PUT /:/rate`
Rate an item.

**Parameters:**
- `identifier` (required): Media provider ID (use `com.plexapp.plugins.library`)
- `key` (required): Rating key of item
- `rating` (required): Rating value (0-10 scale, or -1 to remove rating)


## Playback Sessions

### `GET /status/sessions`
Get active playback sessions across all clients.

**Use cases:**
- Display "now playing" across devices
- Detect conflicts

---

### `GET /status/sessions/history/all`
Get playback history.

**Use cases:**
- Recently played
- Listening statistics

