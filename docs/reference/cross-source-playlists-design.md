# Cross-source playlists design

Status: Stage 1 (private Shared Playlists mixing Plex and Apple Music, owned
by CloudKit, code name `CloudPlaylist`) and Stage 2 (record-hierarchy sharing
with other Apple Accounts) are implemented. The CloudKit schema
([`cloudkit-schema.ckdb`](cloudkit-schema.ckdb)) was deployed to Production on
2026-12-03.

## Invariants

- Each playlist is its own zone in the private database. Records hold plain
  strings, numbers and dates that CloudKit JS can read: no assets, tokens,
  addresses or URLs.
- Never store the merge key (`EnsembleMergeIdentity.normalized` is
  locale-dependent; each device builds both sides) or a source key (Plex keys
  carry an account ID that sharing would expose). Store only the matching
  hints (`plexServerID`, `plexRatingKey`, `appleCatalogID`, `appleLibraryID`).
- Where a song was added from never decides where it plays: rank eligible
  copies by this device's enabled, unhidden sources and Preferred Libraries.
  A conflicting hint is rejected because rating keys are reused.
- Readers ignore unknown fields and edits start from the saved server record.
  A newer schema root makes the playlist read-only; skip newer or malformed items.
- Only database-level zone deletion or omission from a complete nil-token
  listing removes a cached playlist. A missing zone on read or any other
  failure keeps the cache and retries.
- Edits are online. If an edit hits `accountChanged` or an unclear failure,
  tell the user the outcome is unconfirmed and refresh; never retry
  automatically or publish IDs from an old account generation.
- Only the owner shares, stops sharing and deletes; editors add, remove and
  rename; view-only participants play and leave. Until a read proves access, a
  joined playlist is view-only.
- Deploying schema to Production needs Felicity's go-ahead: Production fields
  can't be removed, and an import may drop types the file leaves out.

## Open items

- Hierarchy share with thousands of songs (save, join, size limit), Apple TV
  as a participant, and push delivery to a backgrounded owner are unproven.
- An iCloud data reset seen by a participant, and a catalog ID that does not
  play in a participant's storefront, have no test account yet.
- Remaining P3 polish listed in `ON_DECK.md`.

Full design as of 1ba84358: git show 1ba84358:docs/reference/cross-source-playlists-design.md
