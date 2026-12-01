# Listening History Policy

Listening history is personal data about what the user plays.

- History is recorded only while the "Listening History" setting is on. It is
  on by default and is a general setting, not a per-source one. Turning it off
  records and imports nothing, and keeps what is already stored until the
  user clears it.
- "Clear Listening History" removes every stored listen after confirmation. It
  never touches the library, playlists, or a provider's own play counts.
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
