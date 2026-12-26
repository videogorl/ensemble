# Web client design

Status: approved, step 1 in progress. Written 2026-11-10; decisions 1 to 5 approved by 2026-11-17. Reviewed
against `develop` on 2026-12-24, when Felicity approved sharing the Swift rules (section 4) and starting step 1
(section 7). The longer version, with the finished CloudKit migration and Apple TV sections, is
`git show 0053777d0:docs/reference/web-client-design.md`.

## 1. Goal

A browser version of Ensemble, in the spirit of [Bear's web app](https://web.bear.app/), that shares the user's
Ensemble settings and Shared Playlists with the native apps through iCloud and plays music from Plex directly.

It is a static single-page app on Cloudflare with no backend, apart from one small Worker endpoint for Apple Music
(section 3.5). The browser talks to two services:

- **CloudKit**, through CloudKit JS, for settings, hidden items and Shared Playlists.
- **Plex**, through its HTTP API, for sign-in, the library and streams.

Out of scope for the first release: offline downloads, copying music to devices, gapless playback, Siri, the watch,
and editing Plex playlists.

## 2. What changed since November

| November plan | December 24 |
|---|---|
| Move the key-value settings into CloudKit first | Done 2026-11-29 (`16b2c076`). The key-value fallback is still to be removed; see `ON_DECK.md`. |
| CloudKit holds settings, profile and hidden items | It also holds Shared Playlists and listening history. |
| "The two clients share no code" | Merging, visibility and copy choice are now large and change often: 17 commits to the ten main rule files from 2026-11-17 to 2026-12-24. The clients share them (section 4). |
| Sync accounts, servers and library names | Not built (section 3.4). Useful for web setup, not required for it. |
| Not mentioned | Library visibility profiles do not sync, so the web can't know which libraries a profile hides. |
| Cloudflare Pages | A Worker with static assets, [Cloudflare's preferred route](https://developers.cloudflare.com/workers/static-assets/migrate-from-pages/) and what `ensemble-site` uses. |

## 3. CloudKit contract

### 3.1 What is stored

Container `iCloud.com.videogorl.ensemble`; the exported schema is `cloudkit-schema.ckdb`. CloudKit stores what the
user chose, never merged results: each client merges its own library.

| Zone | Database | Records | Web, first release |
|---|---|---|---|
| `EnsembleSettings` | Private | One `SyncedSetting` per `EnsembleKVSKey` in `SettingsCloudRecord.settingNames`, plus `sharedPlaylistPersonal`, `UserProfile` and `HiddenMediaState` | Read and write |
| `CloudPlaylist-<UUID>`, one per playlist | Private for the owner, shared for everyone else | `CloudPlaylist` root and `CloudPlaylistItem` | Read and write |
| `EnsembleListening` | Private | One `ListeningDay` per device per day, plus `ListeningCleared` | Not used |

### 3.2 Payload details that bite

- `SyncedSetting.payload` is a string: JSON from the existing `Codable` types, except the accent color, which is a
  plain name.
- `HiddenMediaState.mutations` is a **bytes** field holding JSON, not a string. `ListeningDay` payloads are
  zlib-compressed JSON bytes. How CloudKit JS returns bytes fields is not documented; test it.
- Swift's default `JSONEncoder` writes dates as seconds since 2001-01-01. `EnsembleLibraryFlagEntry.updatedAt` is
  the exception: it is already Unix seconds. Decoding through the shared Swift types avoids handling this twice.
- Readers ignore unknown fields and never overwrite a newer `schemaVersion`.

### 3.3 Conflicts and deletion safety

- Writes carry the server change tag. On a conflict, re-read, merge and retry.
- `SettingsCloudMerge` decides: library flags, hidden media and personal Shared Playlist entries merge per entry;
  everything else is last writer wins, server on a tie.
- An empty value is written as an explicit empty payload, never as a deleted record. A missing record means "not
  migrated yet" and a failed fetch means "unknown". Neither clears local data.

### 3.4 Synced accounts, servers and libraries (built)

Native apps publish the source inventory in the private `EnsembleSettings` zone as the
`SyncedSetting` named `ensemble.sync.sourceInventory`. Its payload is a JSON object with an
integer `version` (currently 1) and an `accounts` array.

| Level | Fields |
|---|---|
| Account | `provider` (`plex` or `appleMusic`), `accountID`, `displayName`, `addedAt`, `updatedAt`, optional `removedAt`, `servers` |
| Server (Plex) | `serverID`, `name`, `updatedAt`, optional `afterRemoval`, `libraries` |
| Library | `libraryID`, `title`, `kind` (`music`), `updatedAt` |

All payload timestamps are Unix seconds, with fractional seconds allowed. `updatedAt` tracks
the selected label for each account, server or library. `addedAt` records explicit Plex sign-in. Zero means the
account was observed with no known sign-in time. A Plex name uses the Plex username, then
the account title, then “Plex Account”. Email-like labels are skipped at every level. Server and library labels also exclude connection addresses. The neutral server and library labels are “Plex Server” and “Music Library”. Apple Music uses the
account ID `device`, the name “Apple Music”, and an empty server list.

- Account identity is `provider` plus `accountID`. Servers merge by ID within their account.
  A real label wins over its fallback. Newer labels then win, with a lexical tie-break. Libraries merge by section ID
  within a server and keep entries missing from partial observations. Library switches remain
  in the existing `libraryFlags` record, keyed by source key.
- Only successful explicit Plex removal creates an account tombstone. A later explicit
  sign-in can supersede it. The account retains the latest `removedAt` after sign-in and
  is active when `addedAt` is greater. Servers marked with the latest removal time in
  `afterRemoval` belong to the restored account. Older servers are discarded. A launch
  or refresh preserves `addedAt` and cannot restore a removed account. Absence, failed discovery, token expiry and local Apple Music disablement
  do not create tombstones.
  A removal queued offline can supersede a sign-in from another device when it reconnects.
- The inventory cache requires a matching persisted iCloud owner. Explicit edits wait locally
  for owner confirmation and for Sources to be enabled. Before the first owner is known,
  edits attach to the first confirmed owner. A switch clears the previous owner's edits.
  After sign-out, edits wait for the last owner and are discarded if another owner signs in.
  An outgoing explicit edit is timestamped after the latest sign-in or removal this device
  knows, and restamped on a write conflict. Native Keychain publishes credential changes on
  local edits and resumes credential import or seeding when Sources is enabled. Inventory
  sync then publishes the matching explicit edits. Version 1 readers keep their last good
  value if they receive a malformed or newer inventory.
- The inventory contains no Plex tokens, passwords, account emails or server connection
  addresses. Native accounts and credentials continue through iCloud Keychain as before.
- The web reads the inventory and offers **Sign in** for active Plex accounts that are
  missing from the browser. Plex discovery supplies connections after sign-in. Apple Music
  authorization and its web UI are covered by section 3.5.

### 3.5 Signing in without syncing tokens

Three options were considered.

1. **Sign in on each device.** The baseline: Plex's PIN sign-in on the web,
   MusicKit authorization for Apple Music. Always available as the fallback.
2. **Approve from a signed-in device (recommended for Plex).** The web app
   creates a short Plex PIN and shows it as a QR code and an
   `ensemble://` link. The iPhone or Mac app, already signed in, confirms the
   account and calls `PUT https://plex.tv/api/v2/pins/link` with the code and
   its own token. The web app's pending PIN then returns a **new token of its
   own**. No token crosses iCloud; the web session appears in Plex's
   authorized devices and can be revoked there on its own. This is the call
   plex.tv/link uses, and python-plexapi's `MyPlexAccount.link` makes it, but
   Plex does not document it, and a forum thread reports a 403 (error 1068)
   for some devices. Prototype it before relying on it; option 1 stays.
3. **Store tokens in CloudKit.** Rejected. As plain fields, anyone with a
   web session on the user's Apple Account could read a token with full Plex
   access. CloudKit's encrypted fields would protect them, but developer
   reports say CloudKit JS cannot read encrypted fields (Apple's docs are
   ambiguous), so the web app could not use them anyway.

   Felicity asked on 2026-11-16 whether to move credentials from iCloud
   Keychain to encrypted CloudKit fields so they reach the web. Answer: no.
   - A browser holding only an Apple Account web session can read a field
     only if Apple's servers can decrypt it for that session. So any
     version the web can read is protected less than iCloud Keychain, which
     is always end-to-end encrypted.
   - It would trade a working, end-to-end encrypted path that already
     reaches the watch for a migration of the most sensitive data in the
     app. A mistake there signs the user out on every device.
   - The web would hold a copy of the account's main token in browser
     storage, where one script injection exposes full Plex access. Option 2
     gives the web its own token that can be revoked separately.
   - If option 2 fails in its prototype, a 30-minute CloudKit JS test of
     encrypted fields in the development environment settles whether this
     is even possible before it is reconsidered.

Apple Music on the web needs MusicKit JS, which needs an Apple Music
developer token: a JWT signed with a MusicKit private key, valid for up to
six months. Either embed a token rotated by hand, or mint it from a
Cloudflare Worker (free tier) that keeps the key as a secret. The Worker is
the only server piece in the design; it is needed only for Apple Music.

## 4. Shared rules

### 4.1 Design

The library rules are written once, in Swift. The Apple apps link them; the web app runs the same files compiled to
WebAssembly.

| Layer | Apple apps | Web app |
|---|---|---|
| Screens | SwiftUI | Svelte |
| **Rules: merging, visibility, copy and artwork choice, conflicts** | **`EnsembleRules` and `EnsembleDomain`** | **The same packages as WebAssembly** |
| Plumbing: storage, network, audio | Core Data, CKSyncEngine, AVFoundation | IndexedDB, CloudKit JS, `<audio>` and hls.js |

`EnsembleRules` imports only `Foundation` or `FoundationEssentials`, and `EnsembleDomain`; `scripts/lint.py` enforces
it. A rule takes values
and returns values. Fetching, caching, settings storage and logging stay outside.

### 4.2 Evidence, 2026-12-24

Copies of the merging, visibility, Shared Playlist matching and settings-conflict files were compiled with the
official Swift 6.4.4 WebAssembly SDK and run in Node 26, not in a browser.

- Merging, hidden-item filtering and playlist matching gave the same output as the Mac build on 30,000 synthetic
  tracks. The settings-conflict code compiled and was only partly exercised.
- Merging those tracks took about 165 ms, against 122 ms native.
- With full Foundation the download was **14.9 MB** compressed with brotli, mostly its text library. The real packages
  now build on `FoundationEssentials` and a test program using them is **2.5 MB**, checked in the linker's own list.
- Text matching moved to `EnsembleText`, backed by a table generated from Apple's folding
  (`scripts/generate-folding-table.swift`). It matched Apple's result on every assigned character and 302,000 random
  strings, in English, Turkish and Azeri. The before-and-after comparison of the merge rules is
  identical on 18,614 lines, apart from how accents are encoded in names taken from a file name (201 lines). Swift
  treats both encodings as equal.
- Accepted differences: Tangut and Todhri titles index under their own letter instead of `#`, and full-width `ＥＰ` counts
  as an EP. Some songs with no title that were called `Unknown Track`, `/` or a folder name now get their file name.
  Paths like `.` have no file name, so those songs become `Unknown Track`.
- Not tested: the artwork and bio cascade.

Browser test (`web/`), 2026-12-24, against real accounts and CloudKit's development environment:

| Question | Chromium 159 (Ardia) | Safari |
|---|---|---|
| Load the rules and merge 19,354 tracks | Pass: 59 ms, 240 ms with JSON in and out | Pass: 69 ms and 264 ms, same counts |
| Plex sign-in, servers, paging | Pass: 3 of 3 servers, 1,569 albums | Pass: same |
| Direct file and HLS playback | Pass: about 1 second each to start | Pass: native HLS |
| iCloud sign-in | Failed: "Failed to verify your identity" | Pass |
| Read `EnsembleSettings` | Not run | Pass: the bytes field arrives as base64 and the Swift types decode it |
| Change a setting and restore it | Not run | Pass, with change tags |
| Join, add to and remove from a Shared Playlist owned by another account | Not run | Pass: the owner's iPhone showed the added song |

Not tested: regular Chrome, Firefox and iPhone Safari; a token limited to the real address; playback beyond a few
seconds; Apple Music.

What the first release must handle:

- Loading every library took 99 seconds, mostly 30-second timeouts on home addresses the browser can't reach. Try the
  addresses at the same time and keep the first that answers.
- 26 albums have no title in Plex. The apps' fallback names need to be shared.
- `acceptShares` reported `NETWORK_ERROR` although the join had worked, during a DNS failure on the test Mac. After any
  error, list the shared zones again before showing it.
- An API token limited to `localhost` was refused. The local test uses a token open to any origin. Check that a token
  limited to `https://ensemble.videogorl.app` works before release.

### 4.3 Rejected: a TypeScript port

It needs no Swift toolchain on the web side and downloads almost nothing, but every rule change is made twice. A
quick port of name normalization already differed from Swift on `Straße` and half-width Japanese text. It remains the
fallback if section 7's browser test fails on size or speed; both versions would then run the same example files.

## 5. Web client

### 5.1 Stack

- Vite, TypeScript and Svelte, built to static files in `web/dist`.
- `EnsembleRules` as WebAssembly, called in batches (a library in, a merged list out) rather than per track.
- CloudKit JS from Apple's CDN, and hls.js for Plex transcodes outside Safari.
- IndexedDB as a disposable cache.

### 5.2 Sign-in

- **iCloud:** CloudKit JS sign-in with a web API token created in the CloudKit Console, with
  `https://ensemble.videogorl.app` in its allowed origins.
- **Plex:** the PIN flow (create a PIN, send the user to Plex's auth page, poll for the token), then list servers from
  plex.tv's resources endpoint.

### 5.3 Library

The browser calls Plex servers directly over their `*.plex.direct` HTTPS addresses. Chrome asks before a public site
reaches a home-network address, so onboarding explains that prompt and prefers the remote address when local access is
refused. Covers and audio load from the page, not the worker, so an address counts as playable only once the page has
loaded an image from it. On an iPhone, Safari let the worker reach a home address but refused the page (2026-12-25).
The cache is rebuilt from Plex with paged requests. Safari may delete a site's data after 7 days unused
unless it is installed, so nothing in the cache is authoritative.

### 5.4 Playback

- Direct file streams through an `<audio>` element, and Plex universal transcode (HLS): native in Safari, hls.js
  elsewhere. Both paths stay supported, as on native.
- Media Session API for lock-screen, keyboard and headset controls.
- Known gaps: gapless playback, and reliable background playback on iPhone Safari.

### 5.5 Settings and Shared Playlists

- Fetch zone changes with a saved sync token on launch and window focus; write with the record change tag.
- Hiding or unhiding on the web writes a `HiddenMediaMutation` the native apps pick up. That one record is limited by
  CloudKit's 1 MB per record, roughly several thousand entries.
- CloudKit JS documents custom zones, the shared database and accepting shares. It does not say whether a playlist
  owned by someone else, shared as a whole zone, can be edited. The browser test must prove this.

### 5.6 Offline downloads (installed web app)

Feasible as a progressive web app. Researched 2026-11-17; not prototyped.

- **Install:** a web app manifest plus a service worker make the site
  installable: Add to Home Screen on iPhone and iPad, Add to Dock in Safari
  on the Mac, and Install in Chrome and Edge.
- **Download:** fetch the file from Plex (the same direct-file URL playback
  uses, or a transcoded file for smaller downloads) and write it to the
  Origin Private File System, the browser's private file storage. OPFS
  writes in chunks without holding a whole album in memory. A small
  IndexedDB table records what is downloaded, its source key and size.
- **Play:** the service worker answers requests for a downloaded track from
  OPFS, including byte-range requests so seeking works, and falls through
  to Plex otherwise. The player keeps one code path.
- **Downloads only run while the app is open.** Background Fetch, which lets
  downloads finish after the tab closes, exists only in Chromium, and
  Chromium has proposed deprecating it. So downloads show progress, resume
  where they stopped on next launch, and say so plainly.
- **Storage is not guaranteed.** IndexedDB, OPFS and the Cache API share one
  quota per site. Since Safari 17 an installed web app gets the same quota
  as in the browser, and the 7-day deletion of unused site data does not
  apply to installed apps; a browser tab keeps that risk. The app calls
  `navigator.storage.persist()` and shows usage from
  `navigator.storage.estimate()`, but treats both as best effort: the
  system may still clear downloads when the device runs low on space, and
  reports on whether iOS ever grants `persist()` disagree. On launch the app
  checks the downloads table against OPFS and marks missing files for
  download again instead of failing at play time.
- **Downloads are per browser and per device.** They do not sync, as on
  native. A synced "download this" list could follow later; it would carry
  item identities only.

To prove before building: on an iPhone with the app installed, download an
album, turn on Airplane Mode, force-quit, relaunch and play with seeking;
then leave it for more than 7 days and check the files are still there.

### 5.7 Copying music to devices

Researched 2026-11-17 for a future feature; nothing planned to build yet.
The web can write to a device only when the computer mounts it as a normal
drive, and only in Chromium browsers on the desktop.

| Target | On the web | Notes |
|---|---|---|
| SD card, USB stick, music player that mounts as a drive (Rockbox, many DAPs) | **Yes, Chrome and Edge on the desktop** | The File System Access API: the user picks the card's folder once with `showDirectoryPicker()`, the app keeps the handle and asks again for permission on later visits, then writes files and folders. Safari and Firefox lack the folder picker; there the fallback is downloading a zip to copy by hand. |
| iPod classic, nano, mini, shuffle (disk mode) | **Possible, Chrome and Edge on the desktop, with real work** | Writing the files is the same as an SD card, but the iPod only lists songs that are in its iTunesDB database. TunesReloaded does this in a browser: libgpod compiled to WebAssembly writes the database, and WebUSB reads the model, because some models need a device-specific checksum. A Rockbox iPod needs no database and is just a drive. iPod touch is not possible. |
| Burning an audio CD | **No** | No web API reaches an optical drive, and WebUSB cannot claim USB storage devices. |
| Ripping a CD | **No** | Same reason. |

The native Mac app is the better home for all four. It can write to any
mounted drive with no browser limits, build the iPod database with the same
library, and burn audio CDs through Apple's DiscRecording framework. So the
plan is: build device copying natively on the Mac first; add SD card
copying to the web app only if the web app gets used on Windows or Linux
desktops, where there is no native app.

Format matters for every target. Many players and stock iPod firmware cannot
play FLAC, so copying needs a per-device format choice, using Plex's
transcoder to produce MP3 or AAC.

## 6. Repository and hosting

**Same repository, in a top-level `web/` folder**, so a rule change and both apps that use it land in one commit.

- `ensemble` is public, so the web source is too. No keys or tokens in the folder.
- A Cloudflare Worker with static assets, `ensemble-web`, serves `web/dist` at **`ensemble.videogorl.app`**. It went
  live on 2026-12-25, with iCloud from version 2. `web/wrangler.jsonc` holds its address and `web/public/_headers` its content
  security policy.
- On the public address, Chrome asks before the page may reach a Plex server on the home network. If that is refused,
  the app uses the server's internet address.
- `ensemble.videogorl.me` stays the marketing site, from `ensemble-site`, and keeps universal links. Separate
  addresses also keep the web app's Plex token out of reach of the marketing site's scripts.
- A short `web/CLAUDE.md` covers the web toolchain. Xcode ignores the folder.

## 7. Order of work

1. **Shared rules package.** Move merging, visibility and Shared Playlist copy choice into `EnsembleRules`, then the
   settings conflict rules, then split the ranking in `MergedAssetResolver` from its fetching. The apps behave the same.
2. **Shrink the download.** Done: 14.9 MB to 2.5 MB, with merge results unchanged (section 4.2). Left for the web app:
   - Text matching follows the device's language, which only matters for Turkish and Azeri. A browser has no such setting
     in WebAssembly, so the web app must set `EnsembleText.$localeIdentifier` around every call into the rules,
     including inside detached tasks, which do not inherit it.
   - Names sort with Apple's localized order in the apps and plain text order in WebAssembly. The web must sort what it
     shows with `Intl.Collator`.
   - `Track.platformUnplayableReason` chooses its platform with `#if os(tvOS)`. The web needs to pass in what it can play,
     since a library-only Apple Music song may not play there.
3. **Browser test, then go or no-go.** Done, go on 2026-12-24 (results in section 4.2). Sign in to iCloud and Plex, show one merged album list from the shared rules,
   play a song, change a setting, and edit a Shared Playlist owned by someone else.
   Equal-ranked copies keep the order they are passed in, so the web must list its library in the same order as the apps.
4. **First release:** sign-in, browse, search, play, queue, settings and Shared Playlists. Planned in section 7.1.
5. **Later:** live updates, offline downloads (section 5.6), gapless playback. Device copying (section 5.7) belongs to
   the Mac app first.

`Playlist`, `DisplayPlaylist` and `Hub` stay in `EnsembleCore` until the web needs their rules; they use app storage and
CloudKit types today.

### 7.1 First release

**Done means:** in Chrome and Safari on a Mac, and Safari on an iPhone, a person signs in to Plex, sees the same merged
library as the apps, finds an album, plays it through with a working queue, and edits a Shared Playlist that the other
person's app then shows. With iCloud signed in, the accent color, hidden items and library switches match the apps.

**In:** Songs, Artists, Albums, Genres, Playlists, Favorites, Hidden, Search, Now Playing with queue and lyrics,
library switches, accent color, Shared Playlists, light and dark, phone width.

**Not in:** Apple Music playback (songs that exist only there show dimmed with the reason), Feed, Stats, offline, creating
or inviting people to Shared Playlists, live updates between devices, Visualizer, and editing Plex playlists.

**Sign-in:** iCloud is the only sign-in (Felicity, 2026-12-25). Plex is then connected once per browser, because its
servers need a Plex token and tokens never go in CloudKit. If the iCloud session ends while someone is listening, the
music and settings stay, changes wait, and a banner offers Sign In. Signing out clears both from the browser.

| Slice | Contents | Proves it works |
|---|---|---|
| 1. Library | Plex sign-in, all server addresses tried together, paged load into IndexedDB, rules in a Web Worker, fallback names shared from Swift, Albums and Songs lists | Album count and the first 30 rows match the iPhone; a second launch shows the library before any network reply |
| 2. Browse | App frame, sidebar and phone tabs, Artists, Genres, Playlists, Favorites, album and artist pages, search | Every page works by keyboard, at phone width, in light and dark |
| 3. Playback | One player owning the queue, direct and HLS, best copy choice from the rules, Media Session, plays reported to Plex, Now Playing | An album plays to the end unattended in Chrome and Safari, including one track that needs a transcode |
| 4. iCloud | Settings, hidden items and library switches, conflict retry | A change on the web appears on the iPhone, and the reverse after focusing the window |
| 5. Shared Playlists | Read, play, add, remove, open a share link | The iPhone SE's account sees an added song and its removal |
| 6. Release | `ensemble.videogorl.app` on Cloudflare, a production CloudKit token limited to that address, content security policy | Needs Felicity's approval: DNS, deployment and production CloudKit |

**State:** the Web Worker owns the library and the rules; the page asks it for finished lists. One player object owns
the queue and the audio element. One CloudKit module owns the change tags. A failed or partial load never removes
anything from the cached library.

**Look:** the Mac and iPhone apps' own layout, measurements and accent colors, with the browser's system font. It is not a
separate visual identity.

## 8. Decisions

| Decision | Answer |
|---|---|
| Settings in a CloudKit zone, synced with `CKSyncEngine` | Yes, 2026-11-10; done 2026-11-29 |
| Sync accounts, servers and libraries without tokens | Yes, 2026-11-10; not built |
| Same repository, `web/` folder | Yes, 2026-11-10; reviewed 2026-12-24 |
| Web UI framework | Svelte, 2026-11-10; reviewed 2026-12-24 |
| Web sign-in | iCloud only, with Plex connected after it, 2026-12-25 |
| Address | `ensemble.videogorl.app`, 2026-11-17; reviewed 2026-12-24 |
| Rules written once in Swift and shared as WebAssembly | Yes, 2026-12-24 |
| Build the web app after the browser test | Go, 2026-12-24 |
