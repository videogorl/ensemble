# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users

- **Felicity, the author.** A music collector with a large Plex library and an Apple Music account, who uses the app
  daily on iPhone, Mac, iPad, Apple Watch and Apple TV and cares about the details of her library.
- **"Normies".** People who are not technical and just want their music to work: typically the spouse or family of a
  music collector, using a library someone else set up. They should never need to understand servers, libraries,
  sources or sync to play something.

Both are served by the same app. The collector's depth must not become the other listener's burden.

## Product Purpose

Ensemble is a native music player for Apple devices that plays a personal Plex music library and an Apple Music
library as one collection. It exists so that music a person owns and music they stream sit in one place, with one
library, one queue and one listening history. Success is that music plays reliably for someone who knows nothing
about how it is stored, while the collector can still see and shape everything.

## Positioning

- **Native on every Apple device.** A SwiftUI app for iPhone, iPad, Mac, Apple Watch and Apple TV that follows each
  platform's conventions rather than a cross-platform shell.
- **Plex and Apple Music as one.** One merged library, one mixed queue with handoffs between the two players, and
  combined listening stats across both sources.
- **Information-dense for nerds.** Rich metadata, filtering, stats and insights for people who care about their
  library's details.
- **Private by design.** The user's own servers and the user's own iCloud. There is no Ensemble account and no
  Ensemble server holding anyone's data.

## Operating Context

- Listening happens everywhere a phone, watch, car, TV or Mac is: often one-handed, in the background, on poor or no
  network, and through AirPlay, CarPlay-style remote controls, Siri and the lock screen.
- Libraries are large and come from several places at once: multiple Plex accounts, servers and libraries, some
  owned and some shared, plus the device's Apple Music library.
- A household shares servers. The person who set the server up and the person who just listens open the same app.
- Listening history and settings sync between the user's devices through their iCloud account.

## Capabilities and Constraints

- Sources: Plex (multiple accounts, servers and libraries) and Apple Music (device library, catalog search,
  MusicKit playback). Features that exist for one source should exist for the other where the source allows it.
- Browsing by artists, albums, genres, playlists, favorites and a hub-based Home feed; search; filtering; offline
  downloads; a mixed queue; Now Playing with lyrics and visuals; Stats, Insights and a highlights reel; shareable
  Ensemble links.
- **Native controls first.** Standard platform components and system materials (Liquid Glass where available)
  before custom ones. Custom controls only where the platform has nothing suitable.
- **The accent colour is the user's.** The user's chosen accent colour and profile image drive colour inside the
  app. The interface has no fixed brand colour of its own.
- **Offline and privacy rules.** The app works from cached data without a network, never treats a missing or
  incomplete response as a reason to delete, and sends third parties only the minimum a feature needs.
- Current support, as a fact rather than a fixed design constraint: iOS and iPadOS 17+, macOS 15+, watchOS 10+,
  and tvOS.
- Terminology lives in `VOCABULARY.md`; durable behaviour contracts live in the `app-policies` skill.

## Brand Commitments

- Name: Ensemble. App icon: `AppIcon.icon`.
- Described in the README as "a beautiful, universal Plex Music Player" with "a native, information-dense
  interface".
- No further voice, personality or visual commitments have been confirmed. Not yet decided.

## Evidence on Hand

- The shipping app itself and its changelog (the Notion changelog database referenced in `CLAUDE.md`).
- `README.md` feature list; `VOCABULARY.md`; `docs/` references and investigations.
- The marketing site lives in the sibling `ensemble-site` repository and has no product record of its own yet.
- There are no testimonials, customer counts, press, benchmarks or pricing on hand. Future work must not invent
  them.

## Product Principles

1. **It just plays.** A listener who knows nothing about servers or sources can find and play music without meeting
   those concepts.
2. **Depth on request.** The collector's detail (metadata, sources, stats, settings) is one step away, never in
   the way of the simple path.
3. **One library.** Where a thing exists in both Plex and Apple Music, the app presents one thing and handles the
   difference itself.
4. **The platform's way.** When the system offers a control, gesture or material, Ensemble uses it.
5. **Yours alone.** The user's music, history and settings stay on their devices, their servers and their iCloud.
