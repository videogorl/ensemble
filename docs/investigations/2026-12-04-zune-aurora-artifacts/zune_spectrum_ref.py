"""Reference model of the Zune 4.8 'Spectrum Analyzer DMO' (ZuneEffects.dll) +
ZuneCore.dll band averaging, reconstructed from disassembly.  Float path only
(16-bit / 8-bit PCM input, which is what Zune's decoders deliver).

Usage:  python3 -I zune_spectrum_ref.py   (runs calibration checks and prints tables)
"""
import json, math, os, struct, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
N = 2048                      # FFT size            (ZuneEffects 6a051580: push 0x800)
POWER_SCALE = 2.0 ** -22      # 6a042b28
REF_BIN_HZ = 44100.0 / 2048   # 6a042b18 = 21.533203125
LOW_CUT_HZ = 20.0             # 6a042b00 (float path only)

# 4-term Blackman-Harris, symmetric (divides by N-1)  -- 6a054bc0 / 6a042de8..e00
_n = np.arange(N, dtype=np.float64)
_a = 2 * np.pi * _n / (N - 1)
WINDOW = (0.35875 - 0.48829 * np.cos(_a) + 0.14128 * np.cos(2 * _a)
          - 0.01168 * np.cos(3 * _a)).astype(np.float32)

# The DMO's own lookup tables (dumped from ZuneEffects.dll) are not committed.
# Put them at out/logtables.json to reproduce its rounding exactly; without
# them the closed-form formula below is used, which matches for power >= 1.
_tables = os.path.join(HERE, 'out', 'logtables.json')
if os.path.exists(_tables):
    _t = json.load(open(_tables))
    MANT = np.array(_t['mant'], dtype=np.int32)   # 2048 entries @ 6a0570c0
    EXP = np.array(_t['exp'], dtype=np.int32)     # 256 entries  @ 6a0590c0
else:
    MANT = EXP = None


def power_to_byte(p):
    """Exact table lookup used by the DMO: ~ round(255/80 * 10*log10(p)), clamped 0..255."""
    if MANT is None:
        return power_to_byte_formula(p).astype(np.uint8)
    bits = np.asarray(p, dtype=np.float32).view(np.uint32)
    v = MANT[(bits >> 12) & 0x7FF] + EXP[(bits >> 23) & 0xFF]
    return np.clip(v, 0, 255).astype(np.uint8)


def power_to_byte_formula(p):
    with np.errstate(divide='ignore'):
        v = np.round(255.0 / 80.0 * 10 * np.log10(np.maximum(p, 1e-30)))
    return np.clip(v, 0, 255)


def start_bin(fs):
    """Float path: first bin index s = 1 + (number of bin-width steps to reach >= 20 Hz)."""
    binw = np.float32(fs * (1.0 / 2048))
    f, s = np.float32(0.0), 1
    while not (f >= LOW_CUT_HZ):
        f = np.float32(f + binw); s_next = s + 1
        if f >= LOW_CUT_HZ:
            return s_next
        s = s_next
    return s


def analyse_window(win_samples, fs):
    """One analysis frame for one channel: returns the 1024 'raw' bytes that
    ZuneCore receives (node+0x1018), i.e. TimedLevel.frequency[ch][0..1023]."""
    x = (win_samples.astype(np.float32) * WINDOW)          # window applied in place
    X = np.fft.rfft(x.astype(np.float64))                  # unnormalised, same as split-radix rfft
    P = (np.abs(X[:1024]) ** 2 * POWER_SCALE).astype(np.float32)   # bins 1..1023 used
    s = start_bin(fs)
    raw = np.zeros(1024, dtype=np.uint8)
    n_valid = 1023 - s                                     # j = 0 .. 1022-s
    raw[:n_valid] = power_to_byte(P[s + 1: s + 1 + n_valid])
    return raw


def stream_frames(pcm, fs):
    """Literal model of FUN_6a052ff0 for a single contiguous buffer, including the
    in-place windowing of the retained overlap (samples 0..2047-hop are windowed twice)."""
    hop = fs // 30
    buf = np.zeros(N, dtype=np.float32)
    count, pos, feed_from, frames = 0, 0, 0, []
    while True:
        need = N - count
        if feed_from + need > len(pcm):
            break
        buf[count:] = pcm[feed_from:feed_from + need]
        start_of_frame_ts = pos                      # sample index of timestamp
        # analysis (window in place)
        x = buf * WINDOW
        X = np.fft.rfft(x.astype(np.float64))
        P = (np.abs(X[:1024]) ** 2 * POWER_SCALE).astype(np.float32)
        frames.append((start_of_frame_ts, P))
        buf = x.astype(np.float32)                   # windowed data stays in the buffer
        pos += hop
        if len(frames) == 1:
            feed_from = hop                          # local_10 = start + hop
        else:
            feed_from += hop
        buf[:N - hop] = buf[hop:]                    # memmove retains windowed samples
        count = N - hop
    return frames


def bands_from_raw(raw, num_bands=256):
    """ZuneCore FUN_10061d39: mean of k = 1024 // num_bands raw bytes, / 255."""
    k = 1024 // num_bands
    return np.array([raw[b * k:(b + 1) * k].astype(np.float64).mean() / 255.0
                     for b in range(num_bands)])


def band_freqs(b, fs=44100, num_bands=256):
    k = 1024 // num_bands
    s = start_bin(fs)
    binw = fs / 2048
    bins = [b * k + i + s + 1 for i in range(k) if b * k + i <= 1022 - s]
    if not bins:
        return None
    return bins[0], bins[-1], (bins[0] - 0.5) * binw, (bins[-1] + 0.5) * binw, len(bins)


if __name__ == '__main__':
    # table check
    p = np.float32(10.0) ** np.linspace(-1, 9, 2000).astype(np.float32)
    d = np.abs(power_to_byte(p).astype(int) - power_to_byte_formula(p))
    print('table vs formula max |diff| (P>=1):', int(d[p >= 1].max()))

    for fs in (44100, 48000, 32000, 22050):
        print('fs', fs, 'start bin s =', start_bin(fs), 'hop =', fs // 30,
              'first raw index freq = %.1f Hz' % ((start_bin(fs) + 1) * fs / 2048))

    print('\nUI band -> FFT bins / Hz (44.1 kHz, NumBands=256, 4 raw bytes per band)')
    for b in (1, 2, 3, 4, 6, 10, 12, 25, 40, 51, 64, 80, 90, 102, 115, 128, 160, 179, 204, 255):
        r = band_freqs(b)
        r48 = band_freqs(b, 48000)
        print(f'{b:4d}  bins {r[0]:4d}-{r[1]:4d} ({r[4]} valid)  {r[2]:8.1f} - {r[3]:8.1f} Hz'
              f'   | 48k: {r48[2]:8.1f} - {r48[3]:8.1f} Hz')

    fs = 44100
    t = np.arange(fs * 2)
    print('\ncalibration: steady sine, 16-bit, 44.1k, value published for the band containing it')
    for amp_db in (0, -6, -20, -40, -60):
        A = 32767 * 10 ** (amp_db / 20)
        for f0 in (100.0, 1000.0, 5000.0):
            x = np.round(A * np.sin(2 * np.pi * f0 * t / fs)).astype(np.float32)
            frames = stream_frames(x, fs)
            P = frames[10][1]
            s = start_bin(fs)
            raw = np.zeros(1024, np.uint8); raw[:1023 - s] = power_to_byte(P[s + 1:1024])
            bands = bands_from_raw(raw)
            b = int(np.argmax(bands))
            print(f'  {amp_db:4d} dBFS {f0:6.0f} Hz: peak raw byte {raw.max():3d}, band {b:3d} value {bands[b]:.3f}')
    # LSB dither noise and white noise
    rng = np.random.default_rng(1)
    for name, x in (('TPDF dither (+-1 LSB)', rng.integers(-1, 2, fs * 2) + rng.integers(-1, 2, fs * 2) * 0),
                    ('white noise -20 dBFS rms', np.round(rng.normal(0, 3277, fs * 2)))):
        frames = stream_frames(x.astype(np.float32), fs)
        P = frames[10][1]; s = start_bin(fs)
        raw = np.zeros(1024, np.uint8); raw[:1023 - s] = power_to_byte(P[s + 1:1024])
        bands = bands_from_raw(raw)
        print(f'  {name}: mean raw byte {raw[:1000].mean():.1f}, band mean {bands[:250].mean():.3f}')
    # effective window of the steady-state frames
    w2 = WINDOW.astype(np.float64).copy()
    hop = fs // 30
    w2[:N - hop] *= WINDOW[hop:]
    c = (np.arange(N) * w2).sum() / w2.sum()
    print(f'\nsteady-state effective window: centre of mass at sample {c:.1f} '
          f'(= {(c - (N - hop)) / fs * 1000:+.1f} ms from frame timestamp), '
          f'coherent gain {w2.mean():.4f} vs ideal {WINDOW.mean():.4f}')
