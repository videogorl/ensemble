# Listening History Policy

Listening history is personal data about what the user plays.

- History is recorded only while the "Listening History" setting is on. It is
  on by default and is a general setting, not a per-source one. Turning it off
  records and imports nothing, and keeps what is already stored until the
  user clears it.
- "Clear Listening History" removes every stored listen after confirmation. It
  never touches the library, playlists, or a provider's own play counts.
- Clear starts the log over from now. It drops the listen in progress (the
  next one counts from the Clear), and records a device-local "cleared at"
  time. Imports from every source, including one added or re-added later,
  ignore plays at or before that time and never ask a source for older ones;
  the source cursors are left alone. The switch being turned off and on does
  not change it. Stats update at once through the repository change counter.
- Removing a source or clearing library data does not delete history, and
  history is never removed by a sync or import.
- A failed, partial, or empty import never deletes rows and never moves its
  cursor past data that was not fetched.
- A listen keeps its own snapshot of title, artist, album, and genres, so it
  outlives the library item.
- A play is complete at 90% of the track; moving on after at least two
  seconds but before that is a skip; under two seconds is not recorded.
  Minutes count the seconds actually heard.
- An imported play is dropped when Ensemble already recorded the same play
  (same source and track, within the track's length), so no play counts twice.
- Imports read only the signed-in user's own plays, never other accounts'.
- History stays in the app's own store and is sent to no third party.
- A source that keeps only a running play count (Apple Music) adds one listen per added play when the count
  rises between library passes, minus the completed plays Ensemble recorded itself in that span, dated at the
  song's last-played date. The first pass for a source, and a song first seen later, only set a baseline: counts
  that predate the feature are never turned into plays. A lower count, an unread song, or the switch being off
  writes nothing, and a pass only moves the baseline after it was applied. Plays at or before the Clear are dropped.
