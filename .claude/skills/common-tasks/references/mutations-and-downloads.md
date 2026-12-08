# Mutations And Downloads Recipes

## Playlist And Metadata Mutations

Playlist mutations go through `SyncCoordinator`, which resolves the source's
`MusicSourcePlaylistMutating` capability; metadata edits go through
`MetadataMutationService`. They own validation, optimistic state, remote/queued
results and toast payloads. Views own only presentation, confirmations, and
post-delete routing. Never infer a missing source owner or mutate
smart/read-only targets.

## Menus And Swipes

Add actions to the shared settings/action model and `MediaMenuCatalog`; render
through existing native/SwiftUI menu owners. Use native track-list swipe
delegates. Follow-up actions use an ellipsis.

## Download Targets

1. Persist a stable source-scoped target key.
2. Resolve membership through repositories.
3. Upsert exact source-scoped download records with the selected quality.
4. Remove artifacts only when the last target reference is gone.
5. App delegates and URLSession callbacks must not start their own download
   queue; reconcile through the existing download owner.

Recovery normalizes stale in-progress rows without losing requested quality.
New-download capability gates never disable removal of already local data.

Select the affected [download and lifecycle checks](../../testing/references/downloads-and-lifecycle.md)
for recovery, quality replacement, shared-file removal, or transport changes.
