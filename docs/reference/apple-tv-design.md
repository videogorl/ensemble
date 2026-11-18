# Apple TV app design

Status: planning. Written 2026-11-16 on `docs/apple-tv-feasibility` from
`9e5f5903`. No implementation until Felicity says to start. The settings sync
it depends on is in [web-client-design.md](web-client-design.md) (sections
3.4 to 3.6 and 4); this document covers everything else.

Evidence labels: **[code]** read in source, **[doc]** Apple documentation,
**[device]** measured on the Living Room TV (Apple TV 4K 2nd gen, A12,
tvOS 27), **[est]** estimate or inference.

## 1. Goals

Felicity asked on 2026-11-16 for an Apple TV app where:

1. All sources sync.
2. Each Apple TV profile loads that person's own Ensemble setup.
3. Library access matches the iPhone.
4. Now Playing matches the iPhone, including the visualizers.
5. Setup happens on another Apple device, not with the Siri Remote.

Decided the same day: per-profile Plex sign-in (web-client-design 3.6), and
**no offline downloads on Apple TV**. tvOS may purge anything outside the
app bundle, so downloads would vanish unpredictably. Playback streams, using
the existing stream cache in Caches.

Decided 2026-11-17:

- **Requires tvOS 26.** It has the Liquid Glass design, needs few
  availability branches, and runs on every Apple TV 4K. The tvOS app's
  packages declare `.tvOS(.v26)`; the iOS and macOS floors are unchanged.
- **First release:** browse (Home, Library, Search, Settings), Now Playing
  with the visualizers, plus ambient Now Playing, Apple Music and Top Shelf.
  Full-screen lyrics come later.
- **UI plan format:** a written screen-by-screen spec plus a clickable
  SwiftUI prototype on the tvOS simulator with sample data, reviewed through
  recordings.

## 2. Summary

Most of the hard parts already exist and carry over:

- Playback is a plain `AVAudioEngine` graph with gapless and SmartMix
  (`AudioPlaybackEngine.swift`) [code]. Every API it uses exists on tvOS [doc].
- The classic visualizer reads a main-mixer tap, runs a vDSP FFT and draws
  with Metal (`LiveAudioFeed.swift`, `VisualizerMetalRenderer.swift`). Aurora
  plays back precomputed frequency timelines through Metal with a `Canvas`
  fallback. Both render at half pixel density, so a 4K TV costs about a
  1080p fill [code].
- The wide Now Playing layout (`NowPlayingWidePanelLayout`) is already used
  by iPad, the Mac and the AirPlay external display. It is the starting point
  for a 10-foot layout [code].
- Plex sign-in is already the plex.tv/link PIN flow shared with the watch,
  with no web view or typed password (`PlexAuthService.swift`) [code].
- Settings sync per profile at no extra cost once they move to the planned
  CloudKit zone. Each tvOS profile runs the app with its own iCloud account,
  UserDefaults and keychain [doc].

The new work is a tvOS shell with a focus-engine design, platform gating
across shared code, storage that tolerates purging, and the iPhone-assisted
setup flow.

## 3. Platform facts that shape the design

| Fact | Consequence |
|---|---|
| The User Management entitlement (`runs-as-current-user-with-user-independent-keychain`) gives each profile its own UserDefaults, keychain and CloudKit account; the app relaunches on a profile switch [doc] | No in-app profile handling beyond a clean cold launch. `TVUserManager` change notifications are deprecated; only `shouldStorePreferencesForCurrentUser` remains |
| iCloud Keychain does not sync to tvOS [doc] | `bootstrapSources` would wait about 110 s for credentials that never arrive (`CloudSyncCoordinator.swift:727-775`) [code]. tvOS needs a "no keychain sync" capability that skips straight to sign-in |
| Only Caches and tmp are writable on a real Apple TV. Documents refuses writes (error 513), and Application Support cannot be created, so Core Data and SQLite both fail to open there. A Core Data store at an explicit Caches URL works and persists across launches. UserDefaults crashes the app (signal 6) somewhere between 600 KB and 1.1 MB. The simulator allows all of these [device] | The Core Data store opens at the default Application Support location and calls `fatalError` on failure (`CoreDataStack.swift:36`) [code]. On tvOS it moves to an explicit Caches URL and rebuilds when purged. The simulator cannot prove storage behavior |
| DeviceDiscoveryUI (iPhone-to-TV over the local network) lists only devices on the TV's **default** profile's iCloud account, and needs physical devices [doc] | Cannot be the setup flow for other profiles; see section 5 |
| MusicKit on tvOS: `ApplicationMusicPlayer` (tvOS 15) and `MusicLibraryRequest` (tvOS 16, confirmed in the tvOS 27 SDK interface) exist [doc] | Apple Music can come to tvOS. The spike authorized, listed the library, searched the catalog and played a library song on tvOS 27.2.1 [device]. tvOS 27.0 had a library playback bug (FB25227879) that did not reproduce there |
| MusicKit plays out of process with no audio samples [doc] | Apple Music has no visualizer on any platform, today included (`supportsWaveform` is false) [code]. Apple Music tracks show the artwork backdrop |
| tvOS 27 requires the scene-based app lifecycle [doc] | The tvOS app target starts scene-based |
| `swipeActions`, drag and drop, pull-to-refresh and popovers don't apply on tvOS; `contextMenu` (long press), `Menu`, `.searchable` and `TabView` do [doc] | Swipe actions become context-menu items; refresh becomes a button |

## 4. Sources and library

| Source | Sign-in on tvOS | Library | Notes |
|---|---|---|---|
| Plex | PIN code on the TV, approved from the iPhone (section 5), with plex.tv/link as the fallback | Same paged sync into Core Data, stored in Caches | Already shared with the watch |
| Apple Music | The profile's own Apple Account, a system prompt on the TV; no transfer needed | `MusicLibraryRequest` | Port of `AppleMusicConnector`, which is `#if os(iOS)` throughout today (lines 166-1317) [code]. Apple Music is not on the Mac either |

- The source inventory (web-client-design 3.4) tells a new profile what to
  sign in to: Settings lists each account and server with **Sign in on this
  TV**.
- A first launch on a new profile pays one full library sync. A purge of
  Caches pays it again. Measure both on a large library.
- `CDPendingMutation` (queued playlist edits) is the one item in the store
  that cannot be rebuilt. Flush it on foreground and accept that a purge
  loses unsent edits.
- Everything in Application Support or Documents today moves to Caches or is
  dropped: playback queue (`PlaybackQueueStore.swift:126`), profile
  (`UserProfileStore.swift:159`), lyrics, logs, offline artwork. Downloads,
  background refresh (`BGTaskScheduler`) and background `URLSession` are
  compiled out.

## 5. Setup from another device

### Recommended: iPhone approves through iCloud

Each tvOS profile runs with that person's iCloud account, the same account
as their iPhone. That makes the private CloudKit database a meeting point
that works for every profile, unlike DeviceDiscoveryUI.

1. The TV asks Plex for a link PIN (existing `requestPIN`) and writes a
   `SetupRequest` record to the private database: the PIN code, the device
   name, and an expiry a few minutes out. The code is useless without a
   signed-in Plex account.
2. The iPhone app gets the push and shows **Set up Living Room TV?** with
   the accounts from the source inventory.
3. On approval, the iPhone calls `PUT plex.tv/api/v2/pins/link` with the
   code and its own token. The TV's pending PIN returns the TV's **own**
   token, revocable on its own in Plex. The iPhone deletes the record.
4. The TV keeps showing the code and a plex.tv/link QR code throughout, so
   setup still works if the iPhone is unavailable.

No token passes through iCloud. This reuses web-client-design 3.5 option 2,
so one prototype of the Plex link call serves both the web and the TV.

**Risk found 2026-11-18 [code]:** in the step 4 simulator test,
`PUT /api/v2/pins/link` returned 401 or 403 (error 1068) for every token and
client identifier Ensemble issues. It returned 204 only with Plex Web's own
client identifier and product name, which Ensemble must not impersonate.
Unless Plex accepts a third-party approver, step 8 falls back to the code and
QR on the TV, with the iPhone only opening plex.tv/link prefilled. Check this
before building step 8 or web-client-design 3.5 option 2.
Apple Music needs no transfer.

### General form for future sources

The meeting point stays the same and only the payload varies by source:

- **Sources with a device-code sign-in**, like Plex's link PIN or OAuth's
  device authorization grant (RFC 8628): the TV posts the code, and the
  signed-in iPhone approves it with its own session. The TV gets its own
  revocable credential, and nothing secret is stored.
- **Sources with only a password or API key** (for example a Subsonic-style
  server): the TV generates a one-time key pair and posts the public key.
  The iPhone encrypts the credential to it with CryptoKit (HPKE) and writes
  only the ciphertext. The TV decrypts it into its keychain and deletes the
  record. CloudKit only ever holds ciphertext for a key that never leaves the
  TV, so this doesn't reopen the rejected "tokens in CloudKit" option (3.5
  option 3).
- **System-authorized sources** like Apple Music: nothing to transfer.

Prefer device codes wherever a source offers them, because each device gets
its own credential. Add the sealed payload only when a source without
device codes arrives.

### Alternatives

- **plex.tv/link code only.** Already works. The fallback, not the main
  flow.
- **DeviceDiscoveryUI.** Native and offline, but only for the default
  profile. Not worth a second path.

## 6. Now Playing and visualizers

- Base the tvOS layout on `NowPlayingWidePanelLayout`: controls on the left;
  queue, lyrics and info on the right. Don't use the swipe carousel.
- **Scrubber:** replace the `DragGesture` (`ControlsCard.swift:753-781`) with
  a focusable control driven by the remote's left and right and its touch
  surface. The existing 5% accessibility step is the building block.
- **Transport:** the button styles return plain `self` on tvOS today
  (`ControlsCard.swift:858-887`). Add focusable styles, 10-foot sizes and
  default focus on play/pause.
- **Queue:** `QueueTableView` is UIKit. Start from the macOS SwiftUI `List`
  branch, with reordering through menu actions.
- **Lyrics:** auto-scroll first; tap-to-seek on focusable lines later.
- **Visualizers:** add a `.tvNowPlaying` consumer and a tvOS performance
  tier. Run Aurora at 30 fps; measure the classic visualizer at 60 fps.
  Unknowns: thermals, blur compositing over the Metal view at 4K, and audio
  delay through HDMI or eARC, which `outputLatency` may not report.
- Dark only, dismissed with the remote's Back button.

## 7. Browse shell

Write a small tvOS root rather than adapting the iPad sidebar: a top
`TabView` (Home, Library, Playlists, Search, Settings), a `NavigationStack`
per tab, artwork grids, and a persistent Now Playing entry. View models and
leaf views (cards, artwork, rows) are reused at a 10-foot size tier.

Not reused: `SidebarView`, the mini player, StageFlow, the scroll index,
drag and drop, and the UIKit track tables. `EnsemblePlatformFeaturePolicy`
already maps unknown platforms to SwiftUI `.compactRows`, which needs a
quality check. The app has almost no focus design today (8 focus
references), so this is the largest block of new UI.

## 8. Shared-code gating

- No package declares tvOS. Support, Domain, Plex and Persistence add it
  cleanly; API needs a device-name branch (`PlexClientDeviceInfo.swift`).
  KeychainAccess and Nuke support tvOS [code].
- The trap: `#if os(iOS) … #else` takes the macOS branch on tvOS, and
  `!os(macOS)` silently includes tvOS. EnsembleCore has 56 `os(iOS)` sites
  across 21 files; EnsembleUI has 168. Review each site, rather than stopping
  once it compiles. Prefer `canImport(UIKit)` or a platform capability over
  adding `|| os(tvOS)`.
- Compiled out on tvOS: BackgroundTasks, `beginBackgroundTask`, Intents
  donation and CoreSpotlight, vocal isolation (`AUSoundIsolation`), downloads,
  the watch bridge, and the external-display scene.
- A new `EnsembleTV` app target, not another platform on `Ensemble`, because
  `Ensemble/App` is built on the iOS app delegate.

## 9. Order of work

| # | Step | Size [est] | Depends on |
|---|---|---|---|
| 0 | Device spike: storage, profiles, MusicKit, visualizer cost (section 10) | S | none |
| 1 | Settings to a CloudKit zone with CKSyncEngine (web-client-design 4) | L | none |
| 2 | Packages declare tvOS; gate tvOS-unavailable code | M | none |
| 3 | `EnsembleTV` target, entitlements, composition root, storage in Caches with rebuild | M | 2 |
| 4 | Plex sign-in on the TV, with no wait for keychain sync | S | 3 |
| 5 | Headless milestone: sync a library and play a track with the visualizer | S | 4 |
| 6 | tvOS Now Playing | M | 5 |
| 7 | Browse shell | L | 5 |
| 8 | Source inventory and iPhone-approved setup | M | 1, 4, Plex link prototype |
| 9 | Apple Music on tvOS | M | 3, spike |
| 10 | Two-profile and large-library verification on the Living Room TV | M | 6 to 9 |

Steps 2 to 7 give a Plex-only TV app that uses settings from that TV alone,
before step 1 lands. Don't port `KVSSyncService` to tvOS only to delete it
later: until step 1, the TV keeps its settings locally.

## 10. Device spike

A throwaway app on the Living Room TV, outside the repo, answers what the
simulator cannot:

- Which directories are writable, and whether Core Data opens in Caches but
  fails in Application Support.
- Whether UserDefaults and the CloudKit user record differ between two
  profiles (needs a second profile on the TV).
- MusicKit authorization, a library request, catalog search and library
  playback (FB25227879).
- Visualizer frame time at native and half scale, with the tap running.

Results, 2026-11-16, tvOS 27.2.1 on the Living Room TV [device]:

| Check | Result |
|---|---|
| Signing | CloudKit, the iCloud container and User Management all provisioned for `com.videogorl.ensemble` on tvOS |
| Storage | Caches and tmp writable; Documents write denied (513); Application Support cannot be created; Core Data in Caches persists across launches |
| UserDefaults | Persists; 600 KB works, 1.1 MB kills the process. `shouldStorePreferencesForCurrentUser` is true |
| CloudKit | Account available; user record ID fetch works |
| Audio tap | Runs at 10 callbacks a second with 4,800-frame buffers, not the 1,024 requested; non-silent signal |
| Metal | 59.94 fps, no dropped frames. Simple test bars cost 10.0 ms of GPU time per frame at native 4K and 2.8 ms at half scale; keep the half-scale rendering |
| MusicKit | Authorized. A library request returned 25 songs, catalog search found 5 songs and 4 artists, and `ApplicationMusicPlayer` played a library song (4.6 s in when sampled). FB25227879 did not reproduce on 27.2.1 |
| Profile separation | **Not separated.** In a second profile, the app saw the first profile's UserDefaults, both keychain items, its Caches files and the same CloudKit user. The signed app and its provisioning profile both carry `runs-as-current-user-with-user-independent-keychain`. Cause not yet known; see below |

The profile result contradicts Apple's documentation, and the per-profile
design (sections 1, 3 and 5) depends on it. Both profiles are signed in to
their own Apple Accounts. A retest with a clean reinstall, launched only from
the TV's Home Screen (never from the Mac), gave the same result: one data
container, one keychain, and the default profile's CloudKit user in both. No
documentation or forum report explains it. Remaining hypotheses: per-user
mode does not apply to development-signed installs, or tvOS 27 regressed it.
The same build through TestFlight (tvOS 1.0 build 1, internal group
Nightly, 2026-11-16) did not separate either. The launch counter kept rising
across profiles: Felicity's runs reached 2, a run on Moriah's profile showed
4, and Felicity's next run showed 6. CloudKit returned Felicity's user record
in both profiles. So the development install was not the cause.

Apple Music, Infuse and other shipping apps keep data separate per profile,
so a platform limit seemed unlikely. A control on 2026-11-17 used Apple's own
sample, "Mapping Apple TV users to app profiles" (bundle
`com.videogorl.profilesample`, same entitlement). Each launch was preceded by
an on-screen check of the current profile and a forced stop of the app. Apple's
sample shared its UserDefaults counter across profiles exactly like the spike
(Felicity 1, Moriah 2, Felicity 3), and the spike kept one data container and
one CloudKit user throughout. So the spike is not the cause; something about
this TV, its profiles or tvOS 27.2.1 is. The sample also crashes at launch on
tvOS 27 until it adopts the scene lifecycle.

The second profile is set up correctly: on 2026-11-17 Felicity confirmed it
has its own Apple Account for iCloud, Store and Game Center, and tvOS
describes that account as the one "used to save app data to iCloud". So this
looks like a tvOS 27.2.1 bug, and it applies to Apple's sample too.

Decision (Felicity, 2026-11-17): build per-profile support as designed,
on the platform's profiles with no in-app picker, and treat it as untested
until a check on the Living Room TV passes. The `EnsembleTV` target ships with
the User Management entitlement, and everything per person (settings zone,
keychain, library cache) relies on tvOS to separate it. The owed check is in
[physical-device-backlog.md](physical-device-backlog.md). A report to Apple
through Feedback Assistant, with Apple's sample as the reproduction, is
Felicity's to file.

The tap's larger buffers mean about 100 ms between sample deliveries.
`LiveAudioFeed` schedules by host time, so the bars should stay smooth;
check that on the real visualizer.

## 11. More ideas

- **Ambient Now Playing.** When the remote is idle, fade the controls and run
  the visualizer or Aurora full screen, with the title fading in on track
  changes. `NowPlayingBackdrop` already does most of this.
- **Top Shelf.** Recently played and pinned items on the Home Screen row.
  The extension needs the same User Management entitlement.
- **Hand off to TV.** From the iPhone's Now Playing, send the current queue
  and position to the TV through the same CloudKit meeting point as setup.
- **Siri.** The App Intents design may carry over; third-party intent
  support on tvOS is unverified.
- **Remote niceties.** Swipe on the touch surface to scrub, click the edges
  to skip, long-press play/pause for the queue.
- **Living-room lyrics.** Full-screen synced lyrics over the backdrop.
