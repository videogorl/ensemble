# Mutations Policy

- Shared workflows own mutation validation, remote/queued semantics, optimistic
  persistence, reconciliation, and feedback. Views/ViewModels own presentation,
  confirmation, navigation, and local display state only.
- Mutation capability and disabled reasons come from provider/source/item
  contracts. Missing or malformed ownership fails closed and never inherits
  Plex or the only configured provider's permissions.
- Offline-capable work enters one durable mutation queue only when the resolved
  provider explicitly supports it. Queue records retain the exact owner and all
  referenced source scopes; removing a referenced source prevents replay.
- Plex playlist/rating/scrobble operations may opt into offline replay. Apple
  Music playlist/favorite/library operations remain online-only unless a proven
  provider capability changes that contract.
- Playlist mutations are source-aware. Reject incompatible sources, read-only or
  smart targets, unresolved tracks, and duplicates according to the shared
  resolver. Never rebuild a partially available playlist solely from locally
  synced tracks.
- Same-named regular source playlists may merge across providers; smart,
  editorial, and Shared Playlist kinds stay separate. Rename and hide may target one or all eligible
  constituents. Rating a merged playlist changes every constituent that can be
  rated, and it shows a rating only when they all share it; with merging off, only
  the chosen playlist changes. Other mutations select one exact-source constituent. Merged playlist
  playback and queueing include all constituent tracks, respecting active filters
  in detail views. Adding media to a playlist selects the
  media source first; missing source copies require confirmation before creation.
  The recent-playlist shortcut uses the preferred source's most recently created
  or added-to playlist.
- Merging is presentation-only: exact source records remain stored and reappear
  when disabled. Preferred source order may choose among proven copies but never
  reroutes an explicit mutation, rating, download, or playback owner.
- Album families require the same normalized title, album artist, and release
  year. Edition markers remain part of the title; missing years stay separate.
  A merged album shows every constituent track, then collapses matching rows only
  when Songs merging is enabled. Album playback and queueing use that flattened
  list across every surface, retaining unique tracks from secondary sources;
  preferred-source selection only resolves matching copies. Selecting a song
  retains its exact playback source within that queue.
- Artist matching normalizes case, whitespace, diacritics, width, and typographic
  quotes consistently across Library, Feed, and Watch. Inter-letter bullet and
  middle-dot separators match hyphens; other punctuation remains significant.
- A merged artist, album, or playlist is pinned only when every constituent is
  pinned. Pin and unpin update every exact-source constituent as one reversible
  batch while persistence remains source-scoped.
- Remove from playlist in queue menus: online-only, queue untouched, only for exactly-one-entry songs on ID-deleting sources.
- Playlist membership identity/order and enough display metadata remain durable
  independently of the current library cache, so disabled or unavailable library
  tracks remain visible and removable even when they cannot play/download.
- Accepted mutations update exact local state immediately when safe. Older sync
  snapshots cannot overwrite that optimistic state; background reconciliation
  targets only the affected owner and converges to provider authority.
- A Plex playlist delete returning 404 converges the exact local/queued playlist
  as absent or inaccessible while preserving unrelated/shared artwork and other
  HTTP failures for retry. Diagnostics must not claim server deletion when loss
  of access is also possible.
- Ratings/favorites and scrobbles remain source-exact, apart from merged
  playlist ratings. Apple favorites use the
  provider's binary truth; unsupported removal/dislike operations stay visibly
  unavailable rather than simulated.
- One rule turns a stored rating into a choice on every client: 8+ is Favorite,
  1–4 is Dislike, and 0 or 5–7 is No Rating. A provider's own favorite state
  wins. Tapping a selected rating button removes the rating. Otherwise, setting
  the current category again never rewrites the stored value.
- Quick rating changes to one item save in order and the last choice wins. If
  its save fails, the last saved rating returns.
- Artwork double-tap is an idempotent favorite shortcut: it may add or replay
  feedback, but removal remains an explicit menu action.
- Pins and source-visibility preferences are local reversible mutations.
  Focus-based overrides are temporary and restore the saved preference when
  Focus ends; they do not discard already queued mutations.
- Hidden selections are exact source-scoped roots. Artists derive their albums
  and tracks, albums derive their tracks, and playlists derive nothing. They
  affect newly generated queues but never rewrite the active playback queue.
- Hidden records use last-writer-wins tombstones and may sync independently of
  source credentials through private CloudKit. Unavailable exact identities stay
  dormant; only explicit unhide or a complete authoritative inventory removes one.
- Destructive mutation feedback is explicit and centralized. A failed or partial
  destructive operation never dismisses as full success or silently deletes
  additional local data.

- Transport, server-overload, rate-limit, and cancellation failures never exhaust
  a queued mutation's permanent-failure budget. Unacknowledged work stays pending;
  automatic server-recovery retries use a bounded cadence and preserve source order.
