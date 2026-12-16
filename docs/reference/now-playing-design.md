# Now Playing design system

Now Playing on iPhone, iPad, Mac, the mirrored external display and the iPhone Duo inner display is one
layout system. Every size derives from one column width, the same regions appear everywhere, and controls are
grouped by what they act on. Apple TV and Apple Watch keep their own surfaces and share only the pieces named
here.

Approved 2026-12-09 from the critique in `.impeccable/critique/` and the v3 SwiftUI mockup
(`/private/tmp/claude-501/nowplaying-critique/mockup-v3/`). Revised 2026-12-10 for motion, drawers, depth and
a livelier backdrop. Felicity’s iPhone feedback later that day sets the presentation, spacing, and action rules below.

## Metrics

`NowPlayingMetrics` is resolved once per pane from the pane width and the height available to it. Views read
it; none compute their own sizes.

| Value | Rule |
|---|---|
| `margin` | 8.5% of the pane width, clamped to 28–72 pt. |
| `column` | Pane width minus both margins, at most 520 pt. The column stays the same when height limits the artwork. |
| `stackHeight` | The usable pane height. The compact stack starts 6 pt below the close control’s touch area and the bar ends at the bottom safe area. |
| `artwork` | Centered horizontally and vertically between the grabber and title on iPhone, or in the space above the title on wide layouts. It grows up to the column width and shrinks to leave at least 12 pt of margin on each side vertically when there is room. |
| `scale` | `column / 340`, clamped to 1–1.3. Multiplies type, transport glyphs and the waveform height, so large panes grow their controls instead of shrinking them in a sea of space. |
| Group gaps | Title to scrubber and transport to bar use the same gap, between 12 and 28 pt scaled with the column. Scrubber to transport is 2 pt scaled with the column. |

The title block, scrubber, transport and bar span `column`. Artwork can be narrower to fit the available height.

## Regions

Top to bottom:

1. **Artwork.**
2. **Title block.** Album, title and artist, with tight internal spacing.
3. **Playback.** Scrubber above transport.
4. **Bar.**

The title block, playback controls and bar form the bottom stack. As height decreases, the artwork margins
shrink first, then the two group gaps, then the artwork. On iPhone, opening a drawer moves the
artwork, title and artist into a 56 pt compact header 6 pt below the grabber's touch area. The chips follow
after 8 pt and the drawer fills the former title space, ending 8 pt above the scrubber. The scrubber,
transport and bar keep their positions.

### Artwork row

When the backdrop is the picture (Artist with a photo, or Visualizer), the artwork leaves the hero and sits in a
row directly above the scrubber, in place of the title block. The row is the drawer header's component and
layout: 56 pt artwork, then title and artist, with no album line. Its bottom edge is where the title block's
bottom edge would be, so the scrubber, transport and bar never move between modes. The freed space above
belongs to the backdrop. At large text sizes the row and the drawer header grow to fit both lines; the row
grows upward from its bottom edge.

The row stays put when a drawer opens: the drawer fills the space from the top of the stack to 8 pt above the
row, with its chips at the top. Tapping the row closes an open drawer; with no drawer open it opens the artist.
Color mode and Artist mode for artists without a photo keep the hero and title block.

## Groups

| Group | Members | Home |
|---|---|---|
| Transport | repeat · previous · play/pause · next · shuffle | Below the scrubber. Repeat and shuffle align to the column edges and show a low-opacity circular backdrop behind the glyph when enabled. |
| Navigation | Queue (left circle), Lyrics (right circle) | Bar. The open drawer's button is white glass with a dark glyph. Lyrics shows the filled lyrics symbol when lyrics are available and the outlined `quote.bubble` when not; it is enabled either way. |
| Track and output | The user's pinned slots, then ⋯ | Bar's center capsule. |
| Drawer context | Queue: Smart Mix, Autoplay, History. Lyrics: Chords, Instrumental. | Labeled chips in the drawer’s top safe-area bar. Active chips use a solid accent fill and a black or white label selected for contrast; inactive chips use matching muted primary text and icon colors. History rows start directly below the chips. The empty history state uses the History chip’s glyph. |

The center capsule holds three customizable buttons and ⋯. AirPlay, Favorite and Info are the defaults.
Settings shows the first three choices from saved or synced layouts. The fourth entry in older layouts is
hidden and the stored format stays compatible. On narrow panes, buttons that exceed the capsule’s width
remain available in ⋯.

- **Customize…** appears near the top of ⋯ and opens the Now Playing settings in a sheet over the player.
- ⋯ includes every available action, including pinned actions, with Add to Library grouped with the playlist actions
  and the Favorite toggles at the end of the menu. Add to Recent Playlist uses a clock icon. The History chip uses a
  list icon. Visualizer is configured from Settings → Backdrop rather than secondary actions.
- Playlist actions sit with Add to Library, Save Queue as Playlist, and Clear Queue. Clear Queue appears only in the Queue drawer.
- **Share** offers Ensemble Link, Streaming Link, and Audio File as available. Streaming Link uses the song.link
  lookup to share a URL that works across music services.
- Play counts and other stats stay in library views.

### Title block

The regular 13 pt album line uses 45% primary color, above the bold title. The 17 pt artist line uses 70%
primary color. These sizes are for the default phone size.
The first layout pass reserves all three lines at the current Dynamic Type size, including space for absent
metadata. Larger text takes space from the artwork, and skipping tracks keeps the scrubber, transport and bar in
place. On iPhone and iPad, each button has a 44 pt minimum tap area independent of the visible line height.
VoiceOver reads title, artist, then “Album, [name].” Artist and album buttons dismiss Now Playing and open the
corresponding library page. The track title and lines without a destination are plain text.

### Queue rows

Long-press keeps the full row menu (no stats). iOS rows add swipe actions: a full trailing swipe removes the track
from the queue; the other slots reuse the library's configured `TrackSwipeAction`s. The Mac keeps its menu and
drag-to-reorder.

### Hold to scan

Tapping Previous or Next skips and nudges the glyph in the skip direction on release. Reduce Motion uses a
stationary glyph. Holding either for 0.35 s scans until release when playback supports it.
If scanning cannot start, releasing the button skips as usual. Plex scans forward through the deck's
`AVAudioUnitTimePitch` at 2×, then 4× after 2 s, with pitch preserved. Backward scan seeks back 1.25 s
every 250 ms. Apple Music steps the player's `playbackTime` forward or backward because MusicKit's native
seeking has no effect on streamed tracks. Forward steps stop two seconds before the end when the duration
is known. All steps stop when the queue entry changes. The center of the time row shows 2×, 4× or Rewinding
while scanning, and VoiceOver announces status changes. Activate Previous or Next with VoiceOver to skip and
use the scrubber to seek. The time row also shows why an unavailable track can’t play, and the Queue labels
Autoplay as offline when there’s no connection.

## Platforms

- **iPhone and narrow iPad.** A transparent full-screen cover presents without a system animation. The artwork
  moves from its frame in the mini player to its frame in Now Playing as the backdrop and controls appear.
  The mini player stays mounted for the return flight and its chrome is hidden while the cover owns the pill.
  The cover docks in the reported mini-player frame using its glass or material and artwork geometry. Drag
  down from the close pill, artwork, compact header, drawer chips or an open part of the backdrop to move
  the cover under the finger.
  Crossing the dismissal threshold closes it while dragging. A quick downward flick closes on release and a
  shorter, slower pull springs back. Reduce Motion uses a cross-fade.
  Queue, Lyrics and Info are drawers, not pages: there is no carousel and no horizontal swipe on the content.
  Tapping a circle opens its drawer and tapping it again closes it. A horizontal drag that starts on the Queue or
  Lyrics circle and moves toward the center pulls that drawer open under the finger; past about a third it
  completes on release, otherwise it springs back. A drag elsewhere on the bar does nothing, so it can't collide
  with the scrubber. A drawer list scrolls normally and pulling down from its scroll top closes the drawer.
  Tapping the compact artwork, title or artist closes the drawer. Info opens from
  ⋯ or a pinned Info slot.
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
| Open and close | The artwork springs between the mini player and wherever it rests in Now Playing: the hero, or the artwork row when the backdrop is the picture. The backdrop and controls fade inside one continuous rounded clip. The matching mini-player surfaces exchange visibility at the handoff. Artist mode remembers the last artist's first photo, so reopening for that artist lands in the row directly. |
| Hero to row | When the artist photo arrives (or leaves) while Now Playing is open, the cover glides between the hero and the row with the drawer spring while the title block and row text cross-fade. An open drawer re-frames with the same spring. Reduce Motion cross-fades the two covers. |
| Press | Transport buttons and bar buttons on older systems compress to 0.86 on touch-down, before release, and spring back with overshoot on release (response 0.25, damping 0.55). A light impact haptic fires on touch-down. Liquid Glass supplies the bar’s press feedback on iOS and macOS 26 and later. |
| Track artwork | The last resolved image stays in place while the next loads, then the foreground artwork cuts while the blurred backdrop dissolves over 1.1 s with a mid-transition blur swell (Reduce Motion uses a short 0.25 s fade without blur swell). |
| Pause and play | Paused artwork scales to 0.86 and its shadow drops from *lifted* to *resting*; playing restores both inside the same spring transaction (response 0.55, damping 0.7) so shadow size and opacity bounce with the cover. Scale only, so nothing around it moves. |
| Drawer | The horizontal pull eases the layout and backdrop blur. The hero title fades in place early, and the compact title fades in after the artwork docks. In the artwork row the cover, title and artist stay where they are. On release the spring takes the finger's velocity. |
| Play/pause glyph | Symbol replacement has its own short animation. The press scale and the symbol transition use separate modifiers. |

## Depth

Elevation tokens in `EnsembleDesign` replace the single `Effect.shadow*` token everywhere it is used (12 call
sites), not only in Now Playing. Each level is a wide soft ambient shadow plus a tight key shadow:

| Level | Ambient | Key | Use |
|---|---|---|---|
| `resting` | black 10%, radius 12, y 4 | black 12%, radius 2, y 1 | Cards and rows at rest, paused artwork. |
| `raised` | black 18%, radius 24, y 10 | black 14%, radius 4, y 2 | Floating controls, menus, the mini player. |
| `lifted` | artwork color 35%, radius 40, y 18 | black 20%, radius 6, y 3 | Playing Now Playing artwork. |

Values are *tune*. The artwork color is the artwork projection's dominant color, darkened for light mode.

The drawer scroll surfaces fade at the top and bottom, with system soft edges on iOS and macOS 26+. On compact layouts, the bottom fade stays anchored to the stationary edge above the controls throughout drawer transitions so entering content fades cleanly instead of hard-clipping.
Chips sit in the top safe-area bar. On iPhone the queue spans the screen for native swipe actions and the row
content aligns with the column; "End of recommendations" scrolls as the last row after the final recommended track. Long-pressed rows lift with a rounded preview. Timed lyrics
keep the active and adjacent lines sharp and progressively blur more distant lines, including chord lyrics.
Manual scrolling keeps lines sharp until the lyrics recenter.

## Backdrop

The Backdrop picker in Now Playing settings offers three modes (stored or synced `"artwork"` and unknown values resolve to Color):

- **Color** (default). A 4×4 `MeshGradient` built from five colors sampled from the artwork (`ArtworkPalette`), favoring saturated colors and distinct hues, with a subtle looping move and intra-palette morph shared with the Lock Screen renderer (`NowPlayingColorMesh`).
  Following Zune's Now Playing lighting, each control point follows its own looping path (40 s in Now Playing, 24 s on the Lock Screen) with a gentle organic harmonic and subtle swatch morph, staying static under Reduce Motion and Low Power Mode. Colors cross-fade to the next artwork's palette over 4 s. It reads no audio. Older OS versions and tracks without a palette fall back to blurred artwork.
- **Artist.** Cycles through up to 6 artist photos (for Plex, `art`, `thumb`, and read-only `/arts` and `/posters` via the shared `artistArtworkCandidates` path; for Apple Music, available artist artwork) with slow, speed-capped Ken Burns motion (fixed 24 s per slide, peak pan speed capped at 4% of viewport width per second, 1.5 s cross-fade between photos of the same artist; paused when playback pauses, a drawer opens, or Now Playing is hidden; static first photo in Reduce Motion). Photos load lazily one ahead with at most current and next decoded in memory, skipping tiny images and visual duplicates, and falling back to the single photo if the list fails. Vision detects up to 6 faces (dropping faces below 20% of the largest face's area): with no face detected, the photo pans a speed-capped span centered along the overflowing edge; with one face (or a tight group fitting within 40% width × 28% height of the viewport), it frames the face/group in the upper band and slowly zooms up to 1.24×; with two or more spread faces, it holds a gentle 1.12× scale and pans smoothly across the highest-importance contiguous span of faces (favoring larger, more central faces) that fits the 24 s slide at or under the speed cap. When the material lower scrim is active (not Reduce Transparency or Low Power Mode), the photo may lift so its bottom edge rests no higher than 0.78 of the viewport height, filling the blurred lower region with a vertically mirrored copy of the photo's bottom that scales and moves rigidly with it. An oversized artist name breaks between words (never inside a word) with tight cap-height stacking (~8% gap), sizes dynamically from measured font metrics to a bounded multiple of the viewport width (1.38× while animating, fitted to 88% width static in Reduce Motion), sits over the photo with `.blendMode(.overlay)` tinted by the Now Playing accent color (neutral fallback when no accent is available), and traverses its full width within the speed cap beneath the lower scrim while avoiding detected faces. Changing artists keeps the outgoing artist's photo and name on screen until the new artist's first photo resolves, then cross-fades directly photo-to-photo (with its name overlay); if the new artist has no usable photo, it falls back to the Color backdrop. The album cover stays in the hero until the first photo loads; then the photo fades in over 0.7 s while the cover glides into the artwork row. A progressive lower blur and contrast scrim behind the title block and controls stays mounted and fades opacity in step with the photo cross-fade to guarantee legibility even on light photos.
- **Visualizer.** The full-screen Metal visualizer follows the music using the selected Battery, Bars, or Waves style, with Bars and Waves filling roughly three quarters of the screen height even on quiet tracks. The cover sits in the artwork row. Progressive material blur softens the visualizer behind the playback controls. Controls ease toward the renderer's live CPU-derived dominant color (from the same uniforms and palette phase the shader uses) for all three styles including Battery, published at ~1 Hz through a leaf-scoped observable accent state (so presented menus like ⋯ are never invalidated while open) and passed through the contrast adjustment. Selected from Now Playing settings' Backdrop picker.

Queue, Lyrics and Info blur the Artist photo (including its overlay name) up to 50 pt as they open. Color, Visualizer and the Artist
cover fallback use a material blur that strengthens with drawer progress. Reduce Transparency uses a tint during
drawer motion. Artist and Visualizer use a lower fade in Reduce Transparency or Low Power Mode.

The Aurora Visualizer toggle in Settings turns Aurora off or on app-wide: the root backdrop, StageFlow, external display, and over Color and Artist in Now Playing, using the same Now Playing accent color as the controls. The Backdrop
picker controls the Metal visualizer on the phone, tablet and Mac Now Playing surface, and on StageFlow and the external display. Apple TV keeps its own Aurora / Spectrum / Off picker (and its blurred artwork backdrop).

Color uses a readability wash that pairs with the artwork-derived accent. For cover-based modes (Color and Artist), `NowPlayingAccentContrast` picks the vivid palette swatch furthest from the dominant color (falling back to the dominant's opposite or cyan when all swatches are close, and to neutral monochrome when the cover has no vivid color) and adjusts lightness in OKLCH (preserving hue, binary-searching chroma only to stay inside sRGB gamut) to reach 2.2:1 contrast by default or 3.1:1 when Increase Contrast is enabled, shared across controls, Aurora, and the Artist name overlay alike. Already-legible swatches pass through unchanged.
All Now Playing control glyphs—scrubber waveform, transport buttons, bottom bar navigation circles, capsule slots and ⋯, and top close/grabber chrome—take this accent color (glyphs only; clear Liquid Glass, neutral chip backgrounds, and inactive chip labels/icons stay untinted). Active states remain distinguishable via solid accent fills with contrast-selected labels on open drawer buttons and active chips, filled symbols on active capsule toggles, and a low-opacity circular backdrop behind full-opacity glyphs on enabled Repeat/Shuffle toggles. When artwork yields no usable accent, the neutral fallback preserves today's monochrome look. The accent holds while the next palette loads and follows
the backdrop's cross-fade. Liquid Glass (iOS and macOS 26+) appears on
the inactive `Circle` buttons and the `Capsule` in one `GlassEffectContainer`. Older systems use the existing material fallback in
`EnsembleDesign`. Content, chips and the transport are never glass. Transport glyphs are plain SF Symbols. Every
tappable target is at least 44 × 44 pt on iPhone and iPad. Text uses Dynamic Type styles, multiplied by `scale`;
long titles keep the existing marquee.

## Waveform

Bars are 2 pt wide with 1 pt gaps at every width. The bar count is `floor((width + gap) / (bar + gap))`, the
samples are resampled to that count (the peak of each group when shrinking, interpolation when growing), and the
leftover width is split evenly on both sides. The mini player uses the same renderer. The scrubber’s seek target includes the time row.

## Animated artwork on the Lock Screen

Apple Music's motion album covers are not available to third-party apps. On 2026-12-10 a developer token signed
with the team's MusicKit key (`5XLD88SLPG`, in 1Password) requested `extend=editorialVideo` on six albums that
have motion covers in Apple Music (eleven catalog entries), as a single album, a batch `ids=` request, a localized
request and through `extend[albums]` on tracks. None returned `editorialVideo`; Apple returns only `artwork` and
`editorialNotes`. MusicKit's in-app requests use the same kind of developer token. Only Apple's web player token
gets the attribute, and Ensemble does not use it.

On iOS, Ensemble supplies its own animated backdrops through `MPMediaItemAnimatedArtwork` for supported Plex
tracks. Artist mode uses the first two distinct usable artist photos, shared Now Playing framing and name drift,
and a lower scrim. The 48 s loop cross-fades at 24 s and back to the first photo at the wrap. One photo drifts for
the full loop. An artist without a usable photo gets the blurred album cover fallback. Both the square and 3:4
variants use frame 0 as their preview.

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
- When the mini player has no visible artwork frame, the full-screen player uses a fade.
- Changing the shadow token touches every surface that uses it; each needs a look in light and dark mode.
