# Now Playing design system

Now Playing on iPhone, iPad, Mac, the mirrored external display and the iPhone Duo inner display is one
layout system. Every size derives from one column width, the same regions appear everywhere, and controls are
grouped by what they act on. Apple TV and Apple Watch keep their own surfaces and share only the pieces named
here.

Approved 2026-12-09 from the critique in `.impeccable/critique/` and the v3 SwiftUI mockup
(`/private/tmp/claude-501/nowplaying-critique/mockup-v3/`).

## Metrics

`NowPlayingMetrics` is resolved once per pane from the pane width and the height available to it. Views read
it; none compute their own sizes.

| Value | Rule |
|---|---|
| `margin` | 8.5% of the pane width, clamped to 28–72 pt. |
| `column` | Pane width minus both margins, at most 520 pt. On a pane whose height limits the artwork, the column narrows to the artwork, never below 240 pt. |
| `artwork` | The smaller of `column` and the height left after the title row, the playback group and the bar. |
| `scale` | `column / 340`, clamped to 1–1.3. Multiplies type, transport glyphs and the waveform height, so large panes grow their controls instead of shrinking them in a sea of space. |
| `gap` | 2.2% of the pane height, clamped to 12–24 pt. The only vertical rhythm. |

Every element in the Controls stack spans exactly `column`: artwork, title row, scrubber, transport and bar.
Nothing switches at a size threshold; values move continuously.

## Regions

Top to bottom, on every card and every device:

1. **Hero or header.** The Controls card shows the artwork with the title row under it as one block, centered
   in the space above the playback group. The other iPhone cards show a compact header (56 pt artwork, title,
   artist).
2. **Card content.** Queue, Lyrics or Info, with that card's own chips at the top.
3. **Playback group.** Scrubber and transport, tight inside, with `gap × 1.5` above and below.
4. **Bar.**

On iPhone the playback group and the bar sit at the same position on every card. Swiping changes only the top
two regions.

## Groups

| Group | Members | Home |
|---|---|---|
| Transport | repeat · previous · play/pause · next · shuffle | Playback group. Repeat and shuffle align to the column edges. |
| Navigation | Queue (left circle), Lyrics (right circle) | Bar. The active card's button is white glass with a dark glyph. Lyrics shows the filled lyrics symbol when lyrics are available and the outlined `quote.bubble` when not; it is enabled either way. |
| Track and output | The user's pinned slots, then ⋯ | Bar's center capsule. |
| Card context | Queue: Smart Mix, Autoplay, History. Lyrics: Chords, Instrumental. | Labeled chips at the top of that card. Active chips use the accent tint. |

The capsule's pinned slots are the existing `NowPlayingSecondaryLayout`: every slot stays customizable in
Settings and synced, and the slots drive the capsule. `info` joins `NowPlayingSecondaryAction` so Info can be
pinned. Slots that don't fit between the two circles fold into ⋯ in slot order; ⋯ is fixed, always shows, is the
only ⋯ on screen and houses everything, including what folds out of the capsule. Its menu lists Save Queue as
Playlist on every card first, with Clear Queue beside it only while the Queue card is showing, then the full
track overflow.

Queue rows keep their own row actions. A shared bar can't target one track.

## Platforms

- **iPhone and narrow iPad.** A paging carousel of Queue, Controls, Lyrics and Info. The bar's Lyrics and Queue
  buttons jump to those cards and return to Controls when tapped again. Swiping between cards keeps the order
  Queue · Controls · Lyrics · Info, so the left and right buttons match the swipe directions. A horizontal drag that
  starts anywhere on the bar, including on the Queue or Lyrics button, and passes about 40 pt pages one card in
  that direction with the same animation and haptic as a swipe; a shorter drag stays a tap. The playback group
  does not page: the scrubber's horizontal drag seeks. Info opens from the title, from ⋯, or from a pinned Info
  slot. No page dots.
- **Wide (iPad landscape, Mac, external display, Duo inner display).** Wide when two panes of at least 340 pt fit
  and the view is at least 0.8× as wide as it is tall. The Controls pane is exactly `column + 2 × margin` wide;
  the detail pane is a rounded container taking the rest. The bar's Queue, Lyrics and Info controls choose the
  detail card; tapping the active one hides the pane and the Controls pane centers. No segmented picker, no
  top header.
- **Apple TV.** Save Queue as Playlist and Clear Queue sit in the ⋯ menu on the controls.
- **Duo.** The two panes are an `HStack`. `ArrangementView` is not in the iOS 27.1 or macOS 27 SDKs installed
  here, so the split arrangement is not used yet.
- **External display.** Lays out at the 1024×768 reference and scales to the screen, as today. It follows the
  phone's detail card and pane visibility.

## State

`NowPlayingViewModel` owns `currentPage` (the iPhone carousel card), `detailCard` (Queue, Lyrics or Info on wide
layouts) and `isDetailVisible`. They are separate, so narrowing a Mac window never changes which card is
showing. The external display reads the same values.

## Materials and type

- The backdrop keeps the Aurora and the visualizer (`NowPlayingBackdrop`), unchanged. Active states (chips,
  toggles, active icons) use the app's accent color, never a fixed one; the active bar button stays white glass
  with a dark glyph.
- Liquid Glass (iOS and macOS 26+) only on the bar: two `Circle` buttons and one `Capsule`, in one
  `GlassEffectContainer`. Older systems use the existing material fallback in `EnsembleDesign`. Content,
  chips and the transport are never glass.
- Transport glyphs are plain SF Symbols. Play/pause uses `.contentTransition(.symbolEffect(.replace))`.
- Every tappable target is at least 44 × 44 pt on iPhone and iPad.
- Text uses Dynamic Type styles, multiplied by `scale`; long titles keep the existing marquee.

## Waveform

Bars are 2 pt wide with 1 pt gaps at every width. The bar count is `floor((width + gap) / (bar + gap))`, the
samples are resampled to that count (the peak of each group when shrinking, interpolation when growing), and the
leftover width is split evenly on both sides. The mini player uses the same renderer.

## What this replaces

Per-card title headers, per-card bottom rows with their own spacing, Lyrics' second transport, the page
indicator, `NowPlayingPanelSelector`, the 700 pt `spaciousHeightThreshold`, the 920×620 single/dual switch, and the
fixed `viewportContentMaxWidth`/`Height` caps for Mac.

## Deferred

Artwork-derived backdrop color, motion beyond symbol transitions (pause scale, scrubber growth on touch,
toolbar morphing), and Dynamic Type sizes beyond the current caps.

## Risks

- An older client that re-saves the secondary layout drops an `info` slot it can't decode, clearing the pin on
  every device.
- tvOS compiles some of the same card files; its branches must keep building.
