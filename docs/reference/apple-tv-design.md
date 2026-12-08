# Apple TV app design

Status: the `EnsembleTV` target, browse shell, Now Playing and Top Shelf are
implemented (tvOS 26+). Per-profile isolation is designed but unproven on a
device.

## Invariants

- No offline downloads on Apple TV: tvOS may purge anything outside the app
  bundle. Playback streams through the stream cache in Caches.
- Only Caches and tmp are writable on a real Apple TV, and large UserDefaults
  crash the app; the simulator allows all of these, so it cannot prove storage
  behavior.
- `#if os(iOS) … #else` takes the macOS branch on tvOS, and `!os(macOS)`
  silently includes tvOS. Review each platform conditional; prefer
  `canImport(UIKit)` or a capability check over adding `|| os(tvOS)`.
- iCloud Keychain does not sync to tvOS; setup must not wait for keychain sync.
- Keep the TV client on the shared playback and playlist model; it owns only
  its TV screens.
- Don't claim per-profile CloudKit isolation until a two-account device run
  proves it.

## Open items

- Physical two-profile separation and shared-playlist participant behavior are
  unverified; the CKSyncEngine spike did not prove profile isolation.
- Full-screen lyrics, Siri and Handoff to TV are ideas, not committed work.

Full design as of 1ba84358: git show 1ba84358:docs/reference/apple-tv-design.md
