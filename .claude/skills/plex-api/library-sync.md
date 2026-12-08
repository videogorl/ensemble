# Library Sync Endpoints

## Library Sections

### `GET /library/sections/all`
Get all library sections (music, movies, etc.)

**Response includes:** Section ID, type, title, agent, scanner, uuid, locations

---

### `GET /library/sections/{sectionId}`
Get a specific library section.

**Parameters:**
- `sectionId` (required): Section identifier
- `includeDetails` (optional): Include types, filters, sorts metadata

---

### `GET /library/sections/{sectionId}/all`
Get all items in a section. Primary endpoint for fetching library content.

**Parameters:**
- `sectionId` (required): Section ID
- `type` (optional): Item type (8=artist, 9=album, 10=track)
- `sort` (optional): Sort field (e.g., `titleSort:asc`, `addedAt:desc`)

**Pagination headers:**
- `X-Plex-Container-Start`: Offset
- `X-Plex-Container-Size`: Page size

**Timestamp filters (incremental sync):** `addedAt>=` / `updatedAt>=` with Unix
seconds. With `URLQueryItem`, put the operator in the name (`addedAt>`); the
delimiter supplies `=`. A name ending in `>=` is ignored by PMS. `updatedAt`
catches metadata changes only when PMS advances it.

---

### `GET /library/sections/{sectionId}/albums`
Get albums in a music section.

**Parameters:**
- `sectionId` (required): Section ID

---

### `GET /library/sections/{sectionId}/collections`
Get collections in a section.

**Parameters:**
- `sectionId` (required): Section ID


## Metadata

### `GET /library/metadata/{ids}`
Get metadata for item(s) by rating key.

**Parameters:**
- `ids` (required): Rating key(s), comma-separated for multiple
- `includeChildren` (optional): Include child items
- `includeRelated` (optional): Include related items

Use this endpoint for WebSocket-targeted reconciliation. PMS timeline events identify the exact rating key and media type, while timestamp-filtered section queries may omit a metadata edit when `updatedAt` remains absent or unchanged. Artist edits require refreshing their child albums and tracks; album edits require refreshing their child tracks because Plex repeats parent names in those payloads.

---

### `GET /library/metadata/{ids}/allLeaves`
Get all leaf items (tracks) for an artist or album.

**Use cases:**
- Fetch all tracks for an artist (grandchildren)
- Fetch all tracks for an album (children)

