# Step 6 design: browse, detail, and panes

Status: landed (6a to 6d, 2026-11-10). Detail runs on `DetailScreen`, browse
on `LibraryBrowseScreen`, iPad on `NativeBrowseSection` (native
`NavigationSplitView` on every iPadOS version), and every track list on
`TrackListHost` ([6d note](../investigations/2026-11-10-step-6d-track-list-host.md)).

## Invariants

- Don't restore the deleted `LargeScreenBrowseSplitView` / legacy browse split shell.
- Artist detail builds on `DetailScreen` and keeps its artwork continuity store.

## Open items

- Mac native split: 6c kept the AppKit split; replacing it is optional
  exploration (pop-in re-measured 2026-11-29: 201 ms warm median vs 299 ms).
- Penpot design system: which components to build to spec is undecided.

Full design as of 1ba84358: git show 1ba84358:docs/reference/browse-detail-panes-design.md
