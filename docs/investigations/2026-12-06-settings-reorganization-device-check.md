# Settings reorganization: iPhone 16 Pro check (2026-12-06)

Build: `develop` at `3e40c36b` (Settings merge), installed as 0.4.0 `202612061018.0603` (development-signed Debug),
running from the installed bundle (PID and executable hash recorded in the run directory). Felicity's iPhone 16 Pro on
Minibar over Wi-Fi, dark appearance, real Plex account and Apple Music.

Passed:

- Settings root with real data: profile row with photo, emoji name and "Plex · Apple Music"; Appearance; the two link
  groups; no clipping.
- Profile & Sources: Plex, Apple Music, Preferred Libraries, Add Source, Merging and iCloud Sync labels share one x
  (about 90 pt); Apple Music shows no subtitle when idle.
- The Plex row's "Remove Account…" context menu and swipe-to-delete both open the Remove Account alert; cancelled,
  account kept.
- Background picker vs the Now Playing visualizer toggle on a Plex song: Waves showed the waveform; turning the
  visualizer off in More Actions restored the Aurora backdrop; Settings then read "Background, Aurora".

Not applicable on iPhone: the mini player is not shown inside the Settings sheet, so the clearance check moves to the
iPad Settings tab destination.

Seen: an Apple Music song with Waves selected showed a flat black Now Playing backdrop instead of blurred artwork
(screenshot compared with the Plex artwork backdrop). Logged in `ON_DECK.md`; the Appearance footer no longer promises
artwork for Apple Music.

Left behind: the build above, playback paused on a Plex album, volume lowered, settings as found, phone locked.
