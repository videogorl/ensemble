# Ensemble re-architecture plan

Status: steps 0 to 3 and 6 landed on simulator evidence (as of 2026-11-11).
No structural step is active: step 4 (module split) is parked and step 5
(store and shared model) is dropped. Owner: Felicity.

## Settled decisions

Decided by Felicity; do not reopen without asking.

- Incremental rebuild inside the existing app, shipped on `develop`; no rewrite.
- Multi-source: nothing in shared code is hard-coded to Plex or Apple Music.
  Jellyfin is the expected next source; design interfaces for it, don't build it.
- Core Data stays, with uniqueness constraints where duplicates happened. GRDB
  is parked unless Core Data causes a bug a constraint cannot fix.
- No feature is cut (StageFlow, song.link sharing, moods, cross-source merging,
  the logs screen were each confirmed). Tests that pin replaced internals may
  be deleted with that code.
- Watch: playlist management and downloads are a separate feature project;
  track metadata editing is out.

## Principles

- One owner per piece of state, publishing immutable snapshots; owners expose
  an observable snapshot and an async event stream. No cross-service callbacks
  or `NotificationCenter` between app services.
- Decisions are pure functions; side effects are data run by a thin runner.
- Shared code speaks a source-neutral vocabulary.
- Prefer deleting a path to adding a compatibility layer.

## 7. Verification protocol

Work proceeds on simulator evidence: an exact-UUID simulator, a build proven
to be the one just produced, and the acceptance checks run there. Anything the
simulator cannot prove, or proved only partly, goes in
[`physical-device-backlog.md`](physical-device-backlog.md) with the commit it
applies to, and leaves only with physical evidence. "Verified" is reserved for
work exercised on the physical iPhone. Destructive checks on real data need
explicit approval each time and use disposable items.

## Open items

- Deferred step 3 review findings in `ON_DECK.md`; work them only when authorized.
- How the watch is driven for acceptance is undecided.

Full design as of 1ba84358: git show 1ba84358:docs/reference/rearchitecture-plan.md
