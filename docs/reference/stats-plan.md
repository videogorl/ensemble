# Stats: build plan

Status: Stats, replay views, highlights and Apple Music catalog insights are
shipped. Task record: [Ensemble: Stats view](https://app.notion.com/p/4291906996c081db9a8edc82445ac859).

## Invariants

- A play is reaching 90% of the track (matching Plex scrobbles); leaving after
  at least two seconds is a skip. Minutes count seconds actually heard.
- Stats counts every play the source knows about, across the sources
  connected now; a disconnected source's history is kept but not counted. On
  a server you own, other people's plays are excluded.
- Imported Plex history is refetched, never uploaded to iCloud.
- Clear Listening History is final: nothing at or before its cutoff is
  imported again or uploaded, and the marker removes those plays from other
  devices.
- Incomplete imports and hidden-media filtering never change stored history
  destructively. Hidden media never appears in Stats but its time counts in
  totals; hidden artists are never named in subtitles.
- Stats artist grouping (`StatsArtistKey`) is Stats-only; the library merge
  identity is unchanged.
- Refreshing past plays to current library names must never relabel a play
  through a reused Plex rating key; when in doubt keep the snapshot.

## Open items

- Shared Playlist listen contexts are not represented in playlist insights
  (see `ON_DECK.md`).
- Stats widget and Apple Watch presentation are deferred.
- Finding the signed-in user's Plex `accountID` on a server they own is untraced.
- `music-summaries` is undocumented and may change; treat it as optional.

Full design as of 1ba84358: git show 1ba84358:docs/reference/stats-plan.md
