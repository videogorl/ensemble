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
| `column` | Pane width minus both margins, at most 520 pt. The column stays the same when height limits the artwork. |
| `stackHeight` | The pane height, capped at `column × 1.95` (*tune*) or the height needed for full artwork and controls, whichever is larger. The stack aligns to the bottom, leaving spare room above it. |
| `artwork` | The smaller of `column` and `stackHeight` minus the reserved title block and scrubber, transport, bar and spacing. Artwork is the only element that shrinks for height; it gives way before any gap drops below its minimum. |
| `scale` | `column / 340`, clamped to 1–1.3. Multiplies type, transport glyphs and the waveform height, so large panes grow their controls instead of shrinking them in a sea of space. |
| `gap` | The space left in `stackHeight` after every element, split evenly between the groups ("space-between"), with a minimum of 2% of the available height clamped to 12–24 pt. |

The title block, scrubber, transport and bar span `column`. Artwork can be narrower to fit the available height.

## Regions

Top to bottom, with `gap` between each group:

1. **Track identity.** Artwork and the title block.
2. **Playback.** Scrubber above transport.
3. **Bar.**

When a drawer is open on iPhone, the artwork and title block collapse into the compact header (56 pt artwork,
title, artist) at the top and the drawer fills the space down to the scrubber. The transport, scrubber and bar
never move.

## Groups

| Group | Members | Home |
|---|---|---|
| Transport | repeat · previous · play/pause · next · shuffle | Below the scrubber. Repeat and shuffle align to the column edges. |
| Navigation | Queue (left circle), Lyrics (right circle) | Bar. The open drawer's button is white glass with a dark glyph. Lyrics shows the filled lyrics symbol when lyrics are available and the outlined `quote.bubble` when not; it is enabled either way. |
| Track and output | The user's pinned slots, then ⋯ | Bar's center capsule. |
| Drawer context | Queue: Smart Mix, Autoplay, History. Lyrics: Chords, Instrumental. | Labeled chips in the drawer’s top safe-area bar. Active chips use a solid accent fill and a black or white label selected for contrast. |

The capsule uses the existing `NowPlayingSecondaryLayout`. The default slots are AirPlay, Favorite and Info,
with slot 4 empty. Saved layouts keep their selections. Slots are customizable in Settings and synced.
Slots that don’t fit between the two circles fold into ⋯.

- **Customize…** appears near the top of ⋯ unless it is already on the bar. It opens the Now Playing settings in
  a sheet over the player.
- ⋯ omits actions visible on the bar. On iOS, Dislike remains available when Favorite is pinned.
- Playlist actions sit with Save Queue as Playlist and Clear Queue. Clear Queue appears only in the Queue drawer.
- **Share** offers Ensemble Link, Streaming Link, and Audio File as available. Streaming Link uses the song.link
  lookup to share a URL that works across music services.
- Play counts and other stats stay in library views.

### Title block

The album (13 pt at the default phone size), bold title and artist sit on separate lines in a tight block.
The first layout pass reserves all three lines at the current Dynamic Type size, including space for absent
metadata. Larger text takes space from the artwork, and skipping tracks keeps the scrubber, transport and bar in
place. On iPhone and iPad, each button has a 44 pt minimum tap area independent of the visible line height.
VoiceOver reads title, artist, then “Album, [name].” The title opens Info. Artist and album buttons dismiss Now
Playing and open the corresponding library page. A line with no destination is plain text.

### Queue rows

Long-press keeps the full row menu (no stats). iOS rows add swipe actions: a full trailing swipe removes the track
from the queue; the other slots reuse the library's configured `TrackSwipeAction`s. The Mac keeps its menu and
drag-to-reorder.

### Hold to scan

Tapping Previous or Next skips. Holding either for 0.35 s scans until release when playback supports it.
If scanning cannot start, releasing the button skips as usual. Plex scans forward through the deck's
`AVAudioUnitTimePitch` at 2×, then 4× after 2 s, with pitch preserved. Backward scan seeks back 1.25 s
every 250 ms. Apple Music steps the player's `playbackTime` forward or backward because MusicKit's native
seeking has no effect on streamed tracks. Forward steps stop two seconds before the end when the duration
is known. All steps stop when the queue entry changes. The center of the time row shows 2×, 4× or Rewinding
while scanning, and VoiceOver announces status changes. Activate Previous or Next with VoiceOver to skip and
use the scrubber to seek. The time row also shows why an unavailable track can’t play, and the Queue labels
Autoplay as offline when there’s no connection.

## Platforms

- **iPhone and narrow iPad.** Now Playing is a full-screen cover that zooms out of the mini player's artwork
  (`navigationTransition(.zoom(sourceID:in:))`, the mini player artwork as `matchedTransitionSource`) and
  covers the status bar. The cover uses the system's interactive drag-down with zoom. On iOS 17 or with
  Reduce Motion, drag down on the close control to dismiss. With Reduce Motion, iOS 27 and later cross-fade
  the cover. Earlier versions use the system's default cover transition.
  Queue, Lyrics and Info are drawers, not pages: there is no carousel and no horizontal swipe on the content.
  Tapping a circle opens its drawer and tapping it again closes it. A horizontal drag that starts on the Queue or
  Lyrics circle and moves toward the center pulls that drawer open under the finger; past about a third it
  completes on release, otherwise it springs back. A drag elsewhere on the bar does nothing, so it can't collide
  with the scrubber. A vertical drag down on an open drawer's chips or header, or on its list while scrolled to
  the top, closes it. Info opens from the title, from ⋯, or from a pinned Info slot.
- **Wide (iPad landscape, Mac, external display, Duo inner display).** Wide when two panes of at least 340 pt fit across the available width. The Controls pane is exactly `column + 2 × margin` wide;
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

The motion below uses springs. Reduce Motion uses short fades for the controls and stops the backdrop drift.

| Moment | Motion |
|---|---|
| Open | The zoom transition carries the artwork from the mini player. As it lands the artwork settles from 0.96 with a light overshoot (spring response 0.5, damping 0.62, *tune*); the title, transport, scrubber and bar rise 12 pt and fade in 60 ms behind it. |
| Press | Transport buttons and bar buttons on older systems compress to 0.86 on touch-down, before release, and spring back with overshoot on release (response 0.25, damping 0.55). A light impact haptic fires on touch-down. Liquid Glass supplies the bar’s press feedback on iOS and macOS 26 and later. |
| Track artwork | Artwork changes cross-fade over 1.2 s, or 0.18 s with Reduce Motion. |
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
A gradient mask fades the drawer’s bottom edge. A gradient-masked material sits behind the bar. No full-screen variable blur.

## Backdrop

The backdrop (`NowPlayingBackdrop`) offers three modes in the Now Playing settings, plus the visualizer layered
over any of them:

- **Color.** A `MeshGradient` built from five colors sampled from the artwork, favoring saturated colors and distinct hues, drifting slowly.
  Following Zune's Now Playing lighting, each control point follows its own looping path (about 50 s per loop)
  and the colors cross-fade to the next artwork's palette over 4 s. It reads no audio. Light mode keeps the
  colors saturated under a 35–40% system-background layer instead of today's 70%.
- **Artwork** (default). Blurred artwork with a single readability layer.
- **Artist.** The Plex artist's background art (`art`) panning and zooming slowly through a light blur and vignette, with the artist name set
  large above the readability layer. Offered only while the playing artist has background art; otherwise the Artwork mode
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
leftover width is split evenly on both sides. The mini player uses the same renderer. The scrubber’s seek target includes the time row.

## Animated covers: not available

Apple Music's motion album covers are not available to third-party apps. On 2026-12-10 a developer token signed
with the team's MusicKit key (`5XLD88SLPG`, in 1Password) requested `extend=editorialVideo` on six albums that
have motion covers in Apple Music (eleven catalog entries), as a single album, a batch `ids=` request, a localized
request and through `extend[albums]` on tracks. None returned `editorialVideo`; Apple returns only `artwork` and
`editorialNotes`. MusicKit's in-app requests use the same kind of developer token. Only Apple's web player token
gets the attribute, and Ensemble does not use it.

The Color and Artist backdrops carry the "alive" goal instead. `MPMediaItemAnimatedArtwork` stays unused until
there is a motion source to feed it.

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
