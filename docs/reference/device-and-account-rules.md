# Device and account rules

These hold for every agent and thread; a request in the current conversation can change them.

- **Never:** type at a sign-in, password or passcode prompt (ask Felicity to unlock instead); sign out of or remove
  the Plex account; change data you did not create.
- **iPhone Mirroring:** physical devices only, as a last resort when Device MCP, Xcode and scripted tests can't do
  the check, and only while holding the `mac-gui` device lock.
- **Plex library:** read freely; check with Felicity before anything that mutates it (ratings, playlists other than
  disposable ones, deletions).
- **Disposable test data:** playlists and shortcuts named "ZZ Test…" may be created and must be deleted afterwards.
- **iPhone SE** (`00008030-00090C493C13402E`): no passcode, wake it yourself. It is signed in to an Apple Music test
  account: use only the songs already in that library; no downloads, favorites, settings changes, trials or offers.
  Adding a song to the library needs Felicity's go-ahead, and the app cannot remove it again, so list every song you
  added in your report.
- **iPhone 16 Pro** (`00008140-00023030117B001C`, on Bigmac): Felicity's own phone, so be conservative. No Apple Music
  favorites or library changes, only "ZZ Test…" playlists and shortcuts, volume only down, never pick an AirPlay or
  Bluetooth route (there are HomePods in the house), and lock it when done.
- **Minibar:** mute it before starting playback on the Mac, and confirm it is muted (`osascript -e 'set volume output muted true'`, then `osascript -e 'output muted of (get volume settings)'` prints `true`). The app still renders audio while muted, so visualizers and taps get real input.
- **App Store Connect:** read-only, and touch no other browser tabs.
- **iCloud environments:** a development-signed build uses Development iCloud and keeps its sync state apart from a
  TestFlight build's. Never add the Production environment entitlement to a development build on a device with real
  data: the app cannot see that override on iOS and would send Development state to Production.
- End a device report with what you left behind: installed build, songs or playlists added, playback state, lock state.

