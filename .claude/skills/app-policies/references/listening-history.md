# Listening History Policy

Listening history is personal data about what the user plays.

- History is recorded only while the "Listening History" setting is on. It is on by default and is a general setting,
  not a per-source one. Turning it off records and imports nothing, and keeps what is already stored until the user
  clears it.
- "Clear Listening History" removes every stored listen after confirmation. It never touches the library, playlists,
  or a provider's own play counts.
- Clear starts the log over from now. It drops the listen in progress (the next one counts from the Clear), and
  records a device-local "cleared at" time. Imports from every source, including one added or re-added later, ignore
  plays at or before that time and never ask a source for older ones; the source cursors are left alone. The switch
  being turned off and on does not change it. Stats update at once through the repository change counter.
- Stats, Insights, the reel and Your Week count only the sources that are enabled and not hidden by the active
  visibility profile or Focus filter; a hidden library's listens return when it is shown again. They are never deleted.
- Removing a source or clearing library data does not delete history, and history is never removed by a sync or import.
- A failed, partial, or empty import never deletes rows and never moves its cursor past data that was not fetched.
- A listen keeps its own snapshot of title, artist, album, and genres, so it outlives the library item.
- A play is complete at 90% of the track; moving on after at least two seconds but before that is a skip; under two
  seconds is not recorded. Minutes count the seconds actually heard.
- An imported play is dropped when Ensemble already recorded the same play (same source and track, within the track's
  length), so no play counts twice. Imports read only the signed-in user's own plays.
- Apple Music catalog insights (Deep Cuts, Taste vs the Charts) exist only while an Apple Music source is enabled and
  MusicKit is authorized. They send Apple only the names of the period's top artists, as catalog searches; never
  counts, minutes, song titles or hidden media. A failed lookup leaves the card out.
- A source that keeps only a running play count (Apple Music) adds one listen per added play when a song's count
  rises between passes, minus the completed plays Ensemble recorded itself in that window. Each song has its own
  baseline, moved only after its rows are stored; a song with no baseline, or whose count fell, is only baselined. A
  window that contains a Clear or a switch-off writes nothing and re-baselines. Count rows are reconciled by count,
  never by timestamp, and a synced Ensemble play inside a count row's window removes one of that window's rows.
- History stays in the app's own store and, apart from those artist-name lookups, is sent to no third party. The
  exception is the user's private iCloud database (the `EnsembleListening` zone), which carries only rows of origin
  `ensemble`. Plex imports and Apple play-count rows are derived on each device and never uploaded.
- Each device writes only its own iCloud day records. A row names its author in its id; a device uploads only the
  rows it wrote, and a row from another device is never uploaded again or accepted under this device's name. A
  downloaded row counts like a local one for the double-count rule, in either arrival order.
- Nothing is ever deleted from the iCloud zone. Clear is global through one shared "cleared at" marker that only
  moves forward (the later date wins). A device that reads a later marker clears its own rows started at or before it,
  imported and synced copies included, raises its cutoff, and uploads its days again without them. A marker later
  than the reader's now counts as now. Plays at or before the marker are ignored, whatever order records arrive in.
- The marker is the only remote signal that removes local listening rows, and only when read from a fetched record.
  A missing, partial, empty, or failed response, a deleted record or zone, or an account change never removes local
  rows. A different or unknown iCloud account resets the sync bookkeeping without touching rows or the local cutoff,
  and nothing derived from the old account's state is sent.
- With the switch off nothing new is recorded or uploaded, and queued days wait and resume when it is turned on;
  downloads still apply.
- A synced row never goes backwards (less heard, or un-completed), and the Clear cutoff is checked where rows are
  written, so a late or reordered download cannot bring back what a Clear removed or lower a finished play.
- The author id is device-bound (Keychain, this device only). Records under this device's own name are merged by row
  id, never replaced, in case an id was copied by a restore.
- Every write to the log runs on one serial writer, and each import re-reads the Clear time inside its write, so a
  Clear is ordered against writes already queued. Clear deletes the listens that began at or before it and keeps one
  that began while the delete ran.
