# Step 3 design: shared library writer

Status: landed (3a to 3e) on simulator and iPhone SE evidence as of
2026-11-11 ([close-out](../investigations/2026-11-11-step-3-close-out.md)).
`LibraryWriter` is the only writer of synced library rows, inventory
deletions and sync cursors; connectors (`MusicSourceConnector`) fetch and
return batches.

## Invariants

- Delete library rows only from a complete, authoritative inventory. Deltas,
  failed, denied, partial, cancelled or disagreeing reads never imply deletion.
- A complete but empty Plex library or playlist inventory deletes nothing;
  removing the source is the only way to clear it. An Apple Music library read
  the connector proved complete (`LibraryInventory.emptyIsAuthoritative`) that
  is empty does delete (Felicity, 2026-11-10). The writer has no source-type check.
- Apple Music removals rely on the writer's structural checks, with no second
  confirming read; revisit if a wrongful delete is seen.
- Title and rating edits stay with their mutation owners, not the writer.

## Open items

- Jellyfin connector, generalized connection health and a package split are
  parked until a second server source is scheduled.
- Review the deferred duplicate-row/backfill edge case if the on-device store
  reproduces it.

Full design as of 1ba84358: git show 1ba84358:docs/reference/shared-library-writer-design.md
