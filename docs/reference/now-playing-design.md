# Now Playing design system

Now Playing on iPhone, iPad, Mac, the mirrored external display and the iPhone Duo inner display is one
layout system. Every size derives from one column width, the same regions appear everywhere, and controls are
grouped by what they act on. Apple TV and Apple Watch keep their own surfaces and share only the pieces named
here.

Approved 2026-12-09 from the critique in `.impeccable/critique/` and the v3 SwiftUI mockup
(`/private/tmp/claude-501/nowplaying-critique/mockup-v3/`). Revised 2026-12-10 for motion, drawers, depth and
a livelier backdrop; values marked *tune* are starting points to adjust on the iPhone.

## Metrics

`NowPlayingMetrics` is resolved once per pane from the pane width and the height available to it. Views read
it; none compute their own sizes.

| Value | Rule |
|---|---|
| `margin` | 8.5% of the pane width, clamped to 28–72 pt. |
| `column` | Pane width minus both margins, at most 520 pt. On a pane whose height limits the artwork, the column narrows to the artwork, never below 240 pt. |
| `stackHeight` | The pane height, capped at `column × 1.95` (*tune*). A taller pane centers the stack. |
| `artwork` | The smaller of `column` and `stackHeight` minus the title block, playback group, bar and the minimum gaps. Artwork is the only element that shrinks for height; it gives way before any gap drops below its minimum. |
| `scale` | `column / 340`, clamped to 1–1.3. Multiplies type, transport glyphs and the waveform height, so large panes grow their controls instead of shrinking them in a sea of space. |
| `gap` | The space left in `stackHeight` after every element, split evenly between the groups ("space-between"), never below 12 pt. |

Every element in the Controls stack spans exactly `column`: artwork, title block, transport, scrubber and bar.
Nothing switches at a size threshold; values move continuously.

## Regions

Top to bottom, with `gap` between each group:

1. **Artwork.**
2. **Title block.** Title, artist and album.
3. **Transport.**
4. **Scrubber.**
5. **Bar.**

When a drawer is open on iPhone, the artwork and title block collapse into the compact header (56 pt artwork,
title, artist) at the top and the drawer fills the space down to the transport. The transport, scrubber and bar
never move.

## Groups

| Group | Members | Home |
|---|---|---|
| Transport | repeat · previous · play/pause · next · shuffle | Above the scrubber. Repeat and shuffle align to the column edges. |
| Navigation | Queue (left circle), Lyrics (right circle) | Bar. The open drawer's button is white glass with a dark glyph. Lyrics shows the filled lyrics symbol when lyrics are available and the outlined `quote.bubble` when not; it is enabled either way. |
| Track and output | The user's pinned slots, then ⋯ | Bar's center capsule. |
| Drawer context | Queue: Smart Mix, Autoplay, History. Lyrics: Chords, Instrumental. | Labeled chips at the top of that drawer. Active chips use the accent tint. |

The capsule's pinned slots are the existing `NowPlayingSecondaryLayout`: every slot stays customizable in
Settings and synced, and the slots drive the capsule. `info` and `customize` are `NowPlayingSecondaryAction`s, so
both can be pinned. Slots that don't fit between the two circles fold into ⋯ in slot order; ⋯ is fixed, always
shows, is the only ⋯ on screen and houses everything, including what folds out of the capsule.

The ⋯ menu:

- Save Queue as Playlist and Clear Queue sit in the same section as the playlist actions (Add to Playlist, Remove
  from the current playlist). Clear Queue shows only while the Queue drawer is open.
- Then the rest of the track overflow.
- **Customize…** last. It opens the Now Playing section of Settings in a sheet over Now Playing, so changes show
  as soon as the sheet closes.
- No stats or play-count sections anywhere in Now Playing. They stay in library views.

### Title block

Title, artist and album each on their own line. The title opens Info. Artist and album are separate targets that
dismiss Now Playing and open that artist or album in the library through `NavigationCoordinator.Destination`
(`.artist`, `Destination.album(for:)`), the same plumbing as in-app links. A line with nothing to open is plain
text.

### Queue rows

Long-press keeps the full row menu (no stats). iOS rows add swipe actions: a full trailing swipe removes the track
from the queue; the other slots reuse the library's configured `TrackSwipeAction`s. The Mac keeps its menu and
drag-to-reorder.

### Hold to scan

Tapping previous or next skips. Holding either for 0.35 s scans in that direction until release, then playback
resumes at normal speed. Plex scans through the deck's `AVAudioUnitTimePitch` at 2×, then 4× after 2 s, with
pitch preserved. Apple Music uses the player's `beginSeekingForward()` / `beginSeekingBackward()` and
`endSeeking()`. VoiceOver keeps tap-to-skip; scanning is the scrubber's job there.

## Platforms

- **iPhone and narrow iPad.** Now Playing is a full-screen cover that zooms out of the mini player's artwork
  (`navigationTransition(.zoom(sourceID:in:))`, the mini player artwork as `matchedTransitionSource`) and
  covers the status bar. The system's interactive drag-down dismisses it. With no mini player on screen it uses
  the default cover transition.
  Queue, Lyrics and Info are drawers, not pages: there is no carousel and no horizontal swipe on the content.
  Tapping a circle opens its drawer and tapping it again closes it. A horizontal drag that starts on the Queue or
  Lyrics circle and moves toward the center pulls that drawer open under the finger; past about a third it
  completes on release, otherwise it springs back. A drag elsewhere on the bar does nothing, so it can't collide
  with the scrubber. A vertical drag down on an open drawer's chips or header, or on its list while scrolled to
  the top, closes it. Info opens from the title, from ⋯, or from a pinned Info slot.
- **Wide (iPad landscape, Mac, external display, Duo inner display).** Wide when two panes of at least 340 pt fit
  and the view is at least 0.8× as wide as it is tall. The Controls pane is exactly `column + 2 × margin` wide;
  the detail drawer is a rounded container taking the rest and slides in from the trailing edge while the
  Controls pane moves from center to leading. The bar's Queue, Lyrics and Info controls choose the drawer;
  tapping the active one closes it. No segmented picker, no top header. The Mac keeps its in-window viewport
  presentation.
- **Apple TV.** Save Queue as Playlist and Clear Queue sit in the ⋯ menu on the controls.
- **Duo.** The two panes are an `HStack`. `ArrangementView` is not in the iOS 27.1 or macOS 27 SDKs installed
  here, so the split arrangement is not used yet.
- **External display.** Lays out at the 1024×768 reference and scales to the screen, as today. It follows the
  phone's open drawer.

## State

`NowPlayingViewModel` owns `drawer` (none, Queue, Lyrics or Info) for every layout, plus the drag progress of an
interactive drawer pull while a finger is down. The external display reads the same values. `currentPage`,
`detailCard` and `isDetailVisible` fold into `drawer`.

## Motion

All motion uses springs; nothing uses a fixed-duration curve. Reduce Motion replaces every spring below with a
short cross-fade and stops the backdrop drift.

| Moment | Motion |
|---|---|
| Open | The zoom transition carries the artwork from the mini player. As it lands the artwork settles from 0.96 with a light overshoot (spring response 0.5, damping 0.62, *tune*); the title, transport, scrubber and bar rise 12 pt and fade in 60 ms behind it. |
| Press | Transport buttons and bar buttons compress to 0.86 on touch-down, before release, and spring back with overshoot on release (response 0.25, damping 0.55). A light impact haptic fires on touch-down. One shared `ButtonStyle`. |
| Pause and play | Paused artwork scales to 0.86 and its shadow drops from *lifted* to *resting*; playing restores both (response 0.55, damping 0.7). Scale only, so nothing around it moves. |
| Drawer | Artwork and title move between hero and compact header with `matchedGeometryEffect`, interpolated by the drawer's progress. On release the spring takes the finger's velocity. |
| Play/pause glyph | `.contentTransition(.symbolEffect(.replace))`, unchanged. |

## Depth

Elevation tokens in `EnsembleDesign` replace the single `Effect.shadow*` token everywhere it is used (12 call
sites), not only in Now Playing. Each level is a wide soft ambient shadow plus a tight key shadow:

| Level | Ambient | Key | Use |
|---|---|---|---|
| `resting` | black 10%, radius 12, y 4 | black 12%, radius 2, y 1 | Cards and rows at rest, paused artwork. |
| `raised` | black 18%, radius 24, y 10 | black 14%, radius 4, y 2 | Floating controls, menus, the mini player. |
| `lifted` | artwork color 35%, radius 40, y 18 | black 20%, radius 6, y 3 | Playing Now Playing artwork. |

Values are *tune*. The artwork color is the artwork projection's dominant color, darkened for light mode.

Drawers, the queue and lyrics fade their scroll edges with `scrollEdgeEffectStyle(.soft)` on iOS and macOS 26+.
A gradient-masked material sits behind the bar. No full-screen variable blur.

## Backdrop

The backdrop (`NowPlayingBackdrop`) offers three modes in the Now Playing settings, plus the visualizer layered
over any of them:

- **Color.** A `MeshGradient` built from four to six colors sampled from the artwork, drifting slowly.
  Following Zune's Now Playing lighting, each control point follows its own looping path (about 90 s per loop)
  and the colors cross-fade to the next artwork's palette over 4 s. It reads no audio. Light mode keeps the
  colors saturated under a 35–40% system-background layer instead of today's 70%.
- **Artwork** (default). Today's blurred artwork with its readability layers, the light layer lowered as above.
- **Artist.** The Plex artist's background art (`art`) panning and zooming slowly, with the artist name set
  large behind the content. Offered only while the playing artist has background art; otherwise the Artwork mode
  shows.

The Aurora visualization stays as it is.

Active states (chips, toggles, active icons) use the app's accent color, never a fixed one; the active bar button
stays white glass with a dark glyph. Liquid Glass (iOS and macOS 26+) only on the bar: two `Circle` buttons and
one `Capsule`, in one `GlassEffectContainer`. Older systems use the existing material fallback in
`EnsembleDesign`. Content, chips and the transport are never glass. Transport glyphs are plain SF Symbols. Every
tappable target is at least 44 × 44 pt on iPhone and iPad. Text uses Dynamic Type styles, multiplied by `scale`;
long titles keep the existing marquee.

## Waveform

Bars are 2 pt wide with 1 pt gaps at every width. The bar count is `floor((width + gap) / (bar + gap))`, the
samples are resampled to that count (the peak of each group when shrinking, interpolation when growing), and the
leftover width is split evenly on both sides. The mini player uses the same renderer.

## Animated covers (spike first)

Apple Music's catalog returns `editorialVideo` on albums with motion artwork (square and 3:4 tall HLS streams)
through `MusicDataRequest` with `extend=editorialVideo`. It is not in Apple's public reference. A spike answers,
before any product work:

1. Whether the attribute still comes back for this app's token and storefront, and for which albums.
2. Whether an Apple Music track played through the system player already shows motion art on the lock screen.
3. How to turn the HLS stream into the local file `MPMediaItemAnimatedArtwork` requires (iOS 26+,
   `MPNowPlayingInfoProperty1x1AnimatedArtwork` / `3x4AnimatedArtwork`), and what that costs in storage and data.
4. Whether a Plex album can be matched to a catalog album confidently enough (UPC or exact album and artist);
   no fuzzy matches.

If it holds up: the square video plays in the artwork slot, looping and muted, falling back to the still on Low
Power Mode, Low Data Mode, Reduce Motion or Auto-Play Animated Images off; the lock screen gets the same asset.

## What this replaces

From the first revision: per-card title headers, per-card bottom rows, Lyrics' second transport, the page
indicator, `NowPlayingPanelSelector`, the 700 pt `spaciousHeightThreshold`, the 920×620 single/dual switch, and the
fixed `viewportContentMaxWidth`/`Height` caps for Mac.

From this revision: the iOS sheet presentation and `NowPlayingPresentationSizing`, `NowPlayingCarousel` and its
paging, the bar's anywhere-on-the-bar page swipe, the stats sections in ⋯ and queue menus, and the single
`Effect.shadow*` token.

## Deferred

Dynamic Type sizes beyond the current caps, scrubber growth on touch, and toolbar morphing.

## Risks

- An older client that re-saves the secondary layout drops an `info` or `customize` slot it can't decode,
  clearing the pin on every device.
- tvOS compiles some of the same card files; its branches must keep building after the carousel goes.
- A full-screen cover on iPad loses the sheet's inset look; wide layout covers that, but check iPad portrait.
- The zoom transition needs the mini player's artwork on screen; opening from Siri, a deep link or automation
  falls back to the default transition.
- Changing the shadow token touches every surface that uses it; each needs a look in light and dark mode.
- `editorialVideo` is undocumented and can change without notice; the feature must fail to the still artwork.
