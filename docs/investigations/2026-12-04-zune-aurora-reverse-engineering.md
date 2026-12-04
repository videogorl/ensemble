# How Zune's "aurora" works

Date: 2026-12-04. Subject: Zune desktop software 4.8.2345 (`ZUNE_DORADO_V4.8_RTM.110805-1156`),
running in the Parallels Windows 11 VM on Minibar.

This is a read-only study of the audio-reactive glow in Zune, done so Ensemble's Aurora
visualization can be compared with the original. It changes no Ensemble code.

Method: the managed assemblies were decompiled, all 274 compiled UIX markup files were
disassembled, the native DSP was decompiled in Ghidra, and the result was checked against the
running app with synthetic test tones. Each claim below is marked by how it is known:
**code** (read from the binaries), **measured** (seen in the running app), or **inferred**.

## Short version

- Zune never calls it "aurora". Internally it is the *spectrum analyzer animation*.
- It is not part of the Now Playing page. It is a 90 px strip in the **bottom toolbar** of the
  main window, behind the transport controls, so it shows on every page while music plays.
- The picture is two stacked rows of 40 overlapping soft-glow tiles: orange on top of pink.
  Each tile is one fixed PNG stretched sideways. Audio only changes each tile's **height and
  opacity**. Colour and position never react.
- Each tile follows one narrow frequency band (about 86 Hz wide) from a 2048-point FFT. Only
  20 bands per channel are shown, hand-picked from 256. Bass sits in the middle of the bar and
  treble at the outer edges, left channel on the left half, right channel on the right half.
- The "curves" come from the tile images and their overlap. The "spikes" come from a cube
  (orange) and a square (pink) applied to the band level, which keeps quiet bands flat and
  lets loud ones jump.
- All the smoothing is in the UI layer: each tile glides to a fresh sample every 67 ms
  (orange) or 50 ms (pink). The DSP itself has no attack, decay or peak hold.
- The colourful drifting lights behind Now Playing are a separate effect and do **not** read
  audio at all. They are covered in [the last section](#the-now-playing-background-is-separate).

## Where it shows and when

| Condition | Result | Known by |
|---|---|---|
| Any page with the bottom toolbar (Collection, Quickplay, Now Playing) | Shown | code, measured |
| Settings pages (no toolbar) and device pages (storage gauge takes the bar) | Not shown | code, measured for Settings |
| Mix view | A second copy in the mix layer's toolbar takes over | code |
| Settings > Software > Display > Screen graphics below "Premium" | Not shown | code, measured |
| Paused or stopped | Hidden within 1–2 frames, tiles destroyed | code, measured |
| Muted | Hidden within 1–2 frames | code, measured |
| Volume slider near zero, not muted | Unchanged (the tap is before volume) | measured |
| Video playing | Hidden | code, not tested |
| Gapless track change | No reset | code |

The visibility rule in the markup (`SpectrumAnalyzerAnimation` in `BOTTOMTOOLBAR.UIX`):

```
visible = renderer != GDI && renderingQuality == MaxQuality
          && playing && !playingVideo && !muted
```

## The visual design

### Structure

```
Bottom toolbar body: 90 px tall, docked to the window bottom
 ├ transport controls                     drawn on top
 └ glow panel: margins 50 px left/right
     ├ orange row: further 10 px margins   drawn above pink
     └ pink row:   same rectangle
        each row: 40 tiles; tile i spans i/48 … (i+9)/48 of the row width
```

- **Bar extent:** x = 60 px to W − 60 px of the window. Measured at W = 1516: tile 14 spans
  467–729 px, exactly as predicted. The same fit held at W = 1012.
- **Tile width:** 9/48 (18.75 %) of the bar, stepping by 1/48. Up to 9 tiles of one row cover
  any point, which is what blends separate bands into one continuous curve.
- **Tile height:** 90 px at scale 1, growing upward from the bottom edge. The highest scale is
  1.5, so a tile can reach 135 px and overhang the toolbar. Height does not change with
  window width (measured).
- **No other inputs:** no randomness, no drift, no album-art or theme colour, no per-track
  variation (code).

### The two images

Both are 200 × 25 px PNGs of a single solid colour whose alpha does all the work.

| Layer | File | Colour | Alpha shape |
|---|---|---|---|
| Orange (top) | `NowPlayingAnimationOrange1.png` | `#EC6922` | Transparent at the top, rising roughly linearly to 235/255 at the bottom row; two broad humps across its width near x ≈ 50 and x ≈ 135 |
| Pink (under) | `NowPlayingAnimationPink1.png` | ≈ `#EE2F5D` | About 0 at the top to 212/255 at the bottom; several smaller humps |

Each image is stretched to the tile's width × 90 px. The lumpy sideways alpha, repeated across
40 overlapping tiles, is why the top edge looks organic and not like bars.

### Which band each tile shows

Tiles left to right, by band index (256 linear bands per channel):

- Tiles 0–19, left channel: 255, 204, 179, 160, 128, 115, 102, 90, 80, 64, 51, 40, 25, 12,
  10, 6, 4, 3, 2, 1
- Tiles 20–39, right channel: the same list reversed (1 … 255)

So the selection is dense in the bass and sparse in the treble, even though the underlying
bands are linear. Band 0 (54–140 Hz) is never shown, so the glow ignores sub-bass and most
kick-drum fundamentals.

Measured with pure tones: 958 Hz lit exactly tiles 14 and 25; 5609 Hz lit tiles 9 and 30;
11122 Hz lit tiles 4 and 35; 183 Hz lit the two centre tiles; 700 Hz and 80 Hz (bands that are
not shown) lit nothing. A left-only tone lit only the left half, and likewise for the right.

### From band level to height and opacity

`v` is the band's level from 0 to 1 (defined in the next section).

| Layer | Height scale | Opacity | Resample period | Easing |
|---|---|---|---|---|
| Orange | 1.5 · v³ | 0.5 · v³ | 0.067 s (15 Hz) | Log, weight 2 |
| Pink | 1.5 · v² | 0.5 · v² | 0.05 s (20 Hz) | Log, weight 1 |

Each tile runs a looping two-keyframe animation. At the start of every loop it captures the
band's current value, holds it, and glides from wherever the tile is to the new target by the
end of the loop. That is the only smoothing in the whole chain. Because the two rows resample
at different rates and with different exponents, pink is always the taller, softer base and
orange is the sharper peak riding on it.

Worked examples (90 px tiles):

| Level v | Orange height / opacity | Pink height / opacity |
|---|---|---|
| 0.39 (−40 dBFS tone) | 8 px / 0.03 | 21 px / 0.08 |
| 0.64 (−20 dBFS tone) | 36 px / 0.13 | 56 px / 0.21 |
| 0.89 (0 dBFS tone) | 95 px / 0.35 | 107 px / 0.40 |
| 1.0 (unreachable in practice) | 135 px / 0.5 | 135 px / 0.5 |

Measured heights for a 958 Hz tone at 0, −20 and −40 dBFS: pink 106, 55, 17 px (predicted
107, 56, 21) and orange 85, 36, 9 px (predicted 95, 36, 8).

### Transitions

- **Resume or start:** the whole glow panel animates from 150 % to 100 % width over 0.8 s,
  anchored at the bottom centre, while new tiles glide up from zero (code). In the running
  app the glow only became visible about 0.75 s after the click, already at about 1.1× and
  settling within 90 ms, so most of that animation is not seen (measured).
- **Pause, stop, mute:** no fade. The panel is hidden and its tiles are destroyed (code,
  measured).
- **Per-tile intro sweep:** the markup defines a staggered ripple across the tiles on show,
  but its keyframes multiply by the tile's resting height of zero, so it draws nothing
  (inferred from code).

## The signal path

### Where the audio is tapped

The analysis is a DirectShow pass-through effect, "Spectrum Analyzer DMO"
(`{43BE26DE-0CF0-43FD-BA4E-D301EE4A2ECE}` in `ZuneEffects.dll`), inserted after the decoder
and before the sound renderer. It reads integer PCM in 16-bit scale, analyses the first two
channels, and copies mono to both. It only does work while a UI element is connected.

### The analysis

```
N   = 2048 samples per frame
hop = floor(sampleRate / 30)                 // 1470 at 44.1 kHz, about 30 frames per second
w[n] = 0.35875 − 0.48829·cos(2πn/(N−1)) + 0.14128·cos(4πn/(N−1)) − 0.01168·cos(6πn/(N−1))
                                              // 4-term Blackman-Harris
X   = FFT(samples · w)                        // unnormalised, samples in int16 units
P[k] = |X[k]|² · 2⁻²²
byte[k] = clamp(round(3.1875 · 10·log10(P[k])), 0, 255)     // 80 dB range onto 0…255
band[b] = mean(byte[4b+3 … 4b+6]) / 255      // b = 0…255, value 0…1
```

- **Level scale:** a full-scale sine reads about 237/255 per bin, and the floor (0) is about
  −74 dBFS. Averaging the four bytes is an average in decibels.
- **Band width:** each band is four FFT bins, 86 Hz at 44.1 kHz. The same bin numbers are
  used at 48 kHz, so every band sits about 9 % higher there.
- **Band 255** has only one real bin and can never exceed 0.25.

Frequencies of the bands that are shown, at 44.1 kHz:

| Band | Hz | Band | Hz |
|---|---|---|---|
| 1 | 140–226 | 64 | 5566–5652 |
| 2 | 226–312 | 80 | 6945–7031 |
| 3 | 312–398 | 90 | 7806–7892 |
| 4 | 398–485 | 102 | 8839–8926 |
| 6 | 571–657 | 115 | 9959–10045 |
| 10 | 915–1001 | 128 | 11079–11165 |
| 12 | 1087–1174 | 160 | 13835–13921 |
| 25 | 2207–2293 | 179 | 15472–15558 |
| 40 | 3499–3585 | 204 | 17625–17711 |
| 51 | 4447–4533 | 255 | 22018–22039 |

The full table is in
[`band_table_44100.csv`](2026-12-04-zune-aurora-artifacts/band_table_44100.csv), and a
runnable model of the analyser (it needs `numpy`) is in
[`zune_spectrum_ref.py`](2026-12-04-zune-aurora-artifacts/zune_spectrum_ref.py).

### Timing and hand-off

- Each analysis frame carries the stream time of its first new sample. When the UI asks, it
  gets the first frame at or after the current playback time. No latency offset is applied.
- Values are pushed once per audio buffer passing through the effect, not on a timer. The
  player (`ZuneCore.dll`) averages bins into bands and publishes floats into the UIX render
  engine, keyed by band number (left = n, right = n + 1024). The render engine stores the
  latest value unchanged.
- The UI asks for 256 bands, frequency data only, stereo:
  `CreateSpectrumAnimationSource(256, frequency: true, waveform: false, stereo: true)`.
- A waveform output exists but nothing in the UI uses it, and its right channel is computed
  incorrectly.
- On pause the pushes simply stop. Nothing decays to zero; the UI hides the glow instead.

## What is still uncertain

| Item | Status | How to settle it |
|---|---|---|
| Leakage between bands | The model predicts a faint skirt across neighbouring tiles for a loud pure tone; the running app shows almost none in steady state, and about 0.5 s of it right after resume. The model's "double windowing" reading is probably wrong or incomplete. | Re-read the overlap handling at `ZuneEffects.dll` `0x6a055060` and `0x6a052ff0`, or attach a debugger and dump the byte arrays for a known tone. |
| Exact Log/Exp easing curves | Names and weights are known; the formulas live in native `UIXrender.dll`. | Decompile the keyframe interpolators in `UIXrender.dll`. |
| Push rate | Mechanism known, rate not measured. Rise and fall of a gated tone took 35–65 ms, consistent with the 50 and 67 ms loops. | Count calls at `ZuneCore.dll` `0x10061d39` during playback. |
| Orange and pink update rates separately | Not separated in measurement. | Record at 120 fps and track the two colours. |
| Test tones were 256 kbps MP3 | Zune's `/PlayMedia:` switch would not take WAV. Levels still matched within a few pixels. | Add a WAV to the library if exact levels matter. |
| 24/32-bit sources | A second code path places every band two bins (43 Hz) lower. Not exercised. | Play a 24-bit file. |
| When the UI connects and disconnects | The markup disposes its source on hide; the native reading says the connection lasts until shutdown. | Log `IZuneSpectrumMgr` Connect/Disconnect calls across a pause. |

## The Now Playing background is separate

The drifting coloured lights on the Now Playing page (`BackgroundLightingWithBlend` in
`NOWPLAYINGEFFECTS.UIX`) take no audio input.

- **Lights:** one white fill light at the window centre (radius 800) and two coloured
  "flares" (radius 500). Each flare follows a randomly chosen path of waypoints that loops
  every 90 s with an S-curve ease.
- **Colour:** 5 moods × 5 palettes of fixed colours (in `NOWPLAYINGSTYLES.UIX`). A mood is
  picked at random at start, then a new palette every 20 s, cross-fading over 4 s. Each
  palette supplies a primary colour and one highlight per flare.
- **Album art:** the tile mosaic behind it is desaturated at 35 % opacity, and a random tile
  swaps every 2 s.
- It needs the same Premium graphics level, and it is removed while artist clips play.

## Evidence

The working files are in the session scratchpad on Minibar and will be cleared by macOS
after a few days; the decompilations can be regenerated from the install.

- Managed code and markup: `scratchpad/managed/` (`decomp/` C#, `uib/` disassembled markup,
  `assets/` the two PNGs, `evidence/` annotated excerpts). Key sources:
  `ZuneUI/TransportControls.cs`, `MicrosoftZunePlayback/PlayerInterop.cs`,
  `BOTTOMTOOLBAR.UIX`.
- Native: `scratchpad/native/out/` (`ZuneEffects.c`, `ZuneCore.c`, `ZunePresenter.c`,
  `UIXrender.c`).
- Runtime: `scratchpad/runtime/` (frames, column profiles, measurement scripts). The level
  measurements are kept in
  [`runtime-levels.csv`](2026-12-04-zune-aurora-artifacts/runtime-levels.csv).

Microsoft's binaries, decompiled sources and image assets are deliberately not committed.
