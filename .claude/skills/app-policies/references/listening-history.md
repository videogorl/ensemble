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
- Insights that compare with Apple Music's catalog (Deep Cuts, Taste vs the Charts) exist only while an Apple Music
  source is enabled and MusicKit is authorized, and cover all listening in the period, Plex included. They send Apple
  only the names of the period's top artists, as catalog searches; never counts, minutes, song titles or hidden media.
  A failed lookup leaves the card out.
- A source that keeps only a running play count (Apple Music) adds one listen per added play when a song's count
  rises between the passes that read it, minus the completed plays Ensemble recorded itself in that window, dated at
  the song's last-played date. Each song has its own baseline (count and time), kept by the importer and moved only
  after that song's rows are stored, so a failed import is retried and a song a pass did not read keeps its old
  baseline. A song with no baseline (first pass, added later, first real count) is only baselined, as is a song whose
  count fell. A window that contains a Clear or a switch-off writes nothing and re-baselines. Count rows are reconciled
  by count, never by timestamp: they are exempt from the nearby-play rule, and an Ensemble play that arrives from
  another device inside a count row's window removes one of that window's rows.
- History stays in the app's own store and, apart from those artist-name lookups, is sent to no third party. iCloud sync of it is switched off (`ListeningSyncService.isAvailable`) until Clear is redesigned; nothing uploads, reads or deletes in the zone meanwhile. The designed exception is the user's private
  iCloud database (the `EnsembleListening` zone), which carries only rows of origin `ensemble`. Rows imported from Plex and Apple
  play-count rows (`appleCountDelta`) are derived on each device from its source and never uploaded.
- Each device writes only its own iCloud day records. A row names its author in its id, a device uploads only the
  rows it wrote, and a row from another device is never uploaded again or accepted under this device's name.
- A downloaded row counts like a local one for the double-count rule, in either arrival order.
- Clear deletes this device's iCloud records and local rows, never another device's records, and rows downloaded
  from before the Clear are not applied. A missing, partial, or failed CloudKit response, a remote deletion, a
  deleted zone, or an account change never deletes local rows; it only makes the device upload its days again.
- With the switch off nothing new is recorded or uploaded, and queued days wait and resume when it is turned on;
  downloads still apply.
- A synced row never goes backwards (less heard, or un-completed), and the Clear cutoff is checked where rows are
  written, so a late or reordered download cannot bring back what a Clear removed or lower a finished play.
- The author id is device-bound (Keychain, this device only). Records under this device's own name are merged by row
  id, never replaced, in case an id was copied by a restore.
- Every write to the log (record, import, synced upsert, count rows, delete) runs on one serial writer, and each
  import re-reads the Clear time inside its write, so a Clear is ordered against writes already queued. Clear
  deletes the listens that began at or before it and keeps one that began while the delete ran. A play whose
  completion falls in a count window counts against that window by completion time, and a synced Ensemble play is
  matched to a count row by its span with a few seconds of clock skew.
