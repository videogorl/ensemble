# Smart Shuffle: signals, tuning and what was measured (2026-11-19)

Smart Shuffle orders a shuffle as a chain in which each song is close to the one before it
(`SmartShuffle.swift`, `PlaybackService+SmartShuffle.swift`). This note records what the signals are worth, measured
on one real library, so the weights are not re-argued from taste.

## Data and tools

- Library: one Plex server, 4,037 music tracks in two library sections (3,598 and 439).
- `scripts/automix-lab/shuffle_library.py` saves track metadata, genres and Plex's 100 nearest tracks per track.
- Every file was analysed with the app's own `SmartMixAnalysisService` (release build, on the Mac that holds the
  files; about 1 s per song).
- `scripts/automix-lab/shuffle_sim.py` mirrors `SmartShuffle.order` and `distance` and scores orders against a
  plain shuffle. Data lives in `~/Developer/automix-lab-data/shuffle/` (not in the repo).

## What each signal covers

| Signal | Covers | Notes |
|---|---|---|
| Tempo at beat confidence 0.6 (what SmartMix beat-matches on) | 32% of songs | |
| Tempo at confidence 0.3 | 64% | 98% within 4% of Apple Music's tempo on 311 songs, counting half and double time |
| Key (`SmartMixKey.isTrusted`) | 63% | |
| Plex sonic neighbours (`/library/metadata/{id}/nearest`) | 99.5% | never crosses a library section: 0 of 400,195 links |
| Genre | 88% | "Pop/Rock" is on 71% of tracks; no style or mood tags |

Plex's neighbours are close to independent of tempo and key: a track's five nearest are within 8% tempo 32% of the
time (23% for random pairs) and in a compatible key 25% (20%).

## Result, whole-library shuffle

Share of back-to-back pairs, as shipped (48 random candidates plus up to 24 of the last song's neighbours per place):

| | Plain shuffle | Smart Shuffle |
|---|---|---|
| Tempo within 8% (confidence 0.3) | 9.6% | 47.6% |
| Tempo within 8% at beat-matching confidence | 2.6% | 13.9% |
| Compatible keys | 8.3% | 46.4% |
| Plex neighbours | 3.4% | 73.9% |
| Same artist | 1.5% | 0.1% |
| Same album | 0.3% | 0.0% |

## Findings that shaped the design

- Coverage decides everything for tempo and key: with a quarter of the library analysed, compatible-key pairs fall
  from 47% to 5%. A device only analyses songs as they are prefetched, so tempo and key grow with listening.
- The album and artist rules cost less than one point on every other measure.
- Candidates per place: 8 gives 9% beat-matchable pairs, 24 gives 15%, 64 gives 20%. Weighing every remaining song
  gives 32% but spends the good matches in the first third of the queue and leaves almost none after it.
- A missing neighbour link must count the same as no data. Counting it as "far" keeps the chain inside one library
  (6% of pairs cross, against 20% in a plain shuffle); counting cross-library pairs as unknown but same-library
  non-neighbours as far uses the smaller library up early (41% of it in the first quarter of the queue).
- Neighbours help long queues most. In a 100-song queue drawn from 4,000, only 15% of pairs can be neighbours with
  100 neighbours per song, because few of a song's neighbours are in the queue.
- A neighbour lookup is 16 to 33 KB gzipped at 100 neighbours with `excludeElements=Media,Image,Guid`
  (`includeFields` is ignored). The app asks for 50.

## Original file against Plex's MP3 transcode

Twenty songs, 27 transcodes (320 and 128 kbps, forced re-encode), analysed both ways on macOS:

- Tempo differs by at most 0.03 BPM; the main key matched on all 27; no song crossed the 0.6 trust threshold.
- The beat grid of the transcode sits a constant 11.6 ms later (one analysis hop) on 26 of 27 files, 23.2 ms on one,
  with no drift. `AVAudioFile` removes only 576 of the 1,105 samples of encoder delay; the stream has no Xing header.
- So tempo and key can be shared between variants of a file; a beat grid should be reused only for the same variant.
- Not tested: iOS, other bitrates, offsets past the first 20 s.

## Other sources

- Apple Music: no public tempo, key or similar-songs list; its audio may not be analysed.
- Jellyfin core: Instant Mix and Similar are metadata-based (unconfirmed in official docs). The AudioMuse-AI plugin
  adds sonic similarity with distances, tempo and key.
- OpenSubsonic: `bpm` on songs; similar songs come from the server's agent (Last.fm and others), no distances.

## Borrowing from a copy on another source

With Songs merging on, a queued song with no tempo, key or similarity provider of its own takes them from its copy
on another source, the preferred source first (`MergingProjection.trackTwins`, the same identity and order merging
uses). A source's neighbour ids are mapped back to the queued songs and their copies, so two Apple Music songs whose
Plex copies are neighbours become neighbours. Borrowing happens in the refinement, not in the first order, because
finding copies reads every enabled library's track rows. The merge identity needs album, disc and track numbers and
the duration to the whole second; how many real copies that misses was not measured.

## Scoped, not built

- Sharing analyses between a user's devices: CloudKit private database in the container the app already uses, one
  record per Plex part revision and variant (original or MP3 bitrate), a small tempo and key record synced in bulk
  and the full analysis fetched on demand. `SmartMixAnalysisService.cacheKey` is built from the local file's date and
  size and would have to become a portable key first.
