#!/usr/bin/env python3
"""Simulates Smart Shuffle on the real library and scores it against a plain shuffle.

  shuffle_sim.py <lab-dir> [--out results.json]

Reads <lab-dir>/tracks.json and nearest.json (shuffle_library.py) and analysis-*.jsonl (one line per track from
SmartMixAnalysisService: ratingKey, bpm, beatConfidence, main key). `order` and `distance` mirror SmartShuffle.swift;
change WEIGHTS here to try a tuning, then carry it over.
"""
import collections, glob, json, math, os, random, sys

WEIGHTS = dict(tempo=2.0, key=1.5, neighbour=1.5, genre=1.0, unknown=0.5, artist=6.0, album=12.0,
               tempo_mismatch=0.25, far_neighbour=0.45, jitter=0.2)
SAMPLE, NEIGHBOUR_SAMPLE = 48, 24
# A tempo sorts at BEAT_TRUST; SmartMix beat-matches only at STRICT_BEAT_TRUST.
BEAT_TRUST, STRICT_BEAT_TRUST, KEY_TRUST = 0.3, 0.6, 0.1

def load(lab):
    analysis = {}
    for path in glob.glob(os.path.join(lab, "analysis-*.jsonl")):
        for line in open(path):
            row = json.loads(line)
            analysis[row["ratingKey"]] = row
    path = os.path.join(lab, "nearest.json")
    nearest = {k: dict(v or []) for k, v in json.load(open(path)).items()} if os.path.exists(path) else {}
    songs = []
    for t in json.load(open(os.path.join(lab, "tracks.json"))):
        if t["section"] == "Audiobooks":
            continue
        a = analysis.get(t["ratingKey"], {})
        main = a.get("main")
        songs.append(dict(
            id=t["ratingKey"], title=t["title"], artist=t["artist"], album=t["albumKey"], album_name=t["album"],
            genres=frozenset(t["genres"]), section=t["section"], analysed=bool(a.get("duration")),
            bpm=a.get("bpm") if a.get("beatConfidence", 0) >= BEAT_TRUST else None,
            strict_bpm=a.get("bpm") if a.get("beatConfidence", 0) >= STRICT_BEAT_TRUST else None,
            near=nearest.get(t["ratingKey"], {}),
            key=(main["tonic"], main["mode"]) if main and main["confidence"] >= KEY_TRUST else None,
        ))
    return songs

def tempo_gap(a, b):
    """Distance between two tempos in octaves, half and double time counting as the same: 0 ... 0.5."""
    octaves = abs(math.log2(b / a)) % 1
    return min(octaves, 1 - octaves)

def clashes(a, b):
    (tonic_a, mode_a), (tonic_b, mode_b) = a, b
    if mode_a == mode_b:
        return (tonic_b - tonic_a) % 12 not in (0, 5, 7)
    relative = lambda tonic, mode: tonic if mode == "major" else (tonic + 3) % 12
    return relative(tonic_a, mode_a) != relative(tonic_b, mode_b)

def distance(a, b, w):
    d = 0.0
    if a["album"] and a["album"] == b["album"]:
        d += w["album"]
    elif a["artist"] and a["artist"] == b["artist"]:
        d += w["artist"]
    if a["bpm"] and b["bpm"]:
        d += w["tempo"] * min(1, tempo_gap(a["bpm"], b["bpm"]) / w["tempo_mismatch"])
    else:
        d += w["tempo"] * w["unknown"]
    if a["key"] and b["key"]:
        d += w["key"] if clashes(a["key"], b["key"]) else 0
    else:
        d += w["key"] * w["unknown"]
    near = a["near"].get(b["id"], b["near"].get(a["id"]))
    d += w["neighbour"] * (min(1, near / w["far_neighbour"]) if near is not None else 1)
    if not a["genres"] or not b["genres"]:
        d += w["genre"] * w["unknown"]
    elif a["genres"].isdisjoint(b["genres"]):
        d += w["genre"]
    return d

def order(songs, rng, w=WEIGHTS, sample=SAMPLE, neighbours=NEIGHBOUR_SAMPLE):
    remaining, ordered, previous = list(songs), [], None
    position = {s["id"]: i for i, s in enumerate(remaining)}

    def swap(i, j):
        remaining[i], remaining[j] = remaining[j], remaining[i]
        position[remaining[i]["id"]], position[remaining[j]["id"]] = i, j

    while remaining:
        count = min(sample, len(remaining)) if sample else len(remaining)
        for index in range(count):
            swap(index, rng.randrange(index, len(remaining)))
        best, best_distance = 0, math.inf
        if previous is not None:
            nearby = [position[k] for k in previous["near"] if position.get(k, -1) >= count]
            rng.shuffle(nearby)
            for index in list(range(count)) + nearby[:neighbours]:
                d = distance(previous, remaining[index], w) + rng.uniform(0, w["jitter"])
                if d < best_distance:
                    best, best_distance = index, d
        swap(best, len(remaining) - 1)
        previous = remaining.pop()
        del position[previous["id"]]
        ordered.append(previous)
    return ordered

def plain(songs, rng, **_):
    shuffled = list(songs)
    rng.shuffle(shuffled)
    return shuffled

def score(ordered):
    pairs = list(zip(ordered, ordered[1:]))
    if not pairs:
        return {}
    both_tempo = [(a, b) for a, b in pairs if a["bpm"] and b["bpm"]]
    both_key = [(a, b) for a, b in pairs if a["key"] and b["key"]]
    both_genre = [(a, b) for a, b in pairs if a["genres"] and b["genres"]]
    share = lambda hits, total: round(100 * hits / total, 1) if total else None
    mixable = sum(1 for a, b in pairs if a["strict_bpm"] and b["strict_bpm"]
                  and tempo_gap(a["strict_bpm"], b["strict_bpm"]) <= math.log2(1.08))
    close = sum(1 for a, b in both_tempo if tempo_gap(a["bpm"], b["bpm"]) <= math.log2(1.08))
    return dict(
        pairs=len(pairs),
        same_album=share(sum(a["album"] == b["album"] for a, b in pairs), len(pairs)),
        same_artist=share(sum(a["artist"] == b["artist"] for a, b in pairs), len(pairs)),
        tempo_known=share(len(both_tempo), len(pairs)),
        # Of every pair in the queue: tempos within 8% (half and double time counting), and the same for tempos
        # SmartMix trusts enough to beat-match.
        tempo_close=share(close, len(pairs)),
        blendable=share(mixable, len(pairs)),
        sonic_near=share(sum(b["id"] in a["near"] or a["id"] in b["near"] for a, b in pairs), len(pairs)),
        key_known=share(len(both_key), len(pairs)),
        key_compatible=share(sum(not clashes(a["key"], b["key"]) for a, b in both_key), len(both_key)),
        harmonic=share(sum(not clashes(a["key"], b["key"]) for a, b in both_key), len(pairs)),
        genre_shared=share(sum(not a["genres"].isdisjoint(b["genres"]) for a, b in both_genre), len(both_genre)),
    )

def average(scores):
    keys = scores[0].keys()
    return {k: (round(sum(s[k] for s in scores if s[k] is not None) / max(1, sum(s[k] is not None for s in scores)), 1))
            for k in keys}

def masked(songs, coverage, rng):
    """The same songs with only `coverage` of the analysed ones known, as on a device that has played few of them."""
    return [s if rng.random() < coverage else {**s, "bpm": None, "strict_bpm": None, "key": None} for s in songs]

def deciles(ordered):
    """Share of blendable pairs in each tenth of the queue: shows where a greedy chain runs out of good matches."""
    pairs = list(zip(ordered, ordered[1:]))
    size = max(1, len(pairs) // 10)
    out = []
    for start in range(0, size * 10, size):
        chunk = pairs[start:start + size]
        out.append(round(100 * sum(1 for a, b in chunk if a["bpm"] and b["bpm"] and tempo_gap(a["bpm"], b["bpm"]) <= math.log2(1.08)) / max(1, len(chunk)), 1))
    return out

def main(lab, out):
    songs = load(lab)
    rng = random.Random(7)
    music = [s for s in songs if s["section"] == "Music"]
    by_artist = collections.Counter(s["artist"] for s in music)
    top_artist = by_artist.most_common(1)[0][0]
    scenarios = {
        "Whole library": songs,
        "Music section": music,
        "Electronic": [s for s in songs if "Electronic" in s["genres"]],
        f"One artist ({top_artist})": [s for s in music if s["artist"] == top_artist],
        "Random 100 songs": rng.sample(music, 100),
        "Random 30 songs": rng.sample(music, 30),
    }
    results = dict(
        library=dict(
            songs=len(songs), analysed=sum(s["analysed"] for s in songs),
            tempo_trusted=sum(bool(s["bpm"]) for s in songs), key_trusted=sum(bool(s["key"]) for s in songs),
            both=sum(bool(s["bpm"] and s["key"]) for s in songs), neither=sum(not s["bpm"] and not s["key"] for s in songs),
            no_genre=sum(not s["genres"] for s in songs),
            genres=collections.Counter(g for s in songs for g in s["genres"]).most_common(12),
            bpm=[round(s["bpm"]) for s in songs if s["bpm"]],
        ),
        scenarios={}, coverage={}, sample={}, weights={}, deciles={}, listing=[],
    )
    runs = 5
    for name, pool in scenarios.items():
        results["scenarios"][name] = dict(
            count=len(pool),
            plain=average([score(plain(pool, rng)) for _ in range(runs)]),
            smart=average([score(order(pool, rng)) for _ in range(runs)]),
        )
    for coverage in (1.0, 0.5, 0.25, 0.1, 0.0):
        pool = masked(music, coverage, rng)
        results["coverage"][str(coverage)] = dict(
            plain=average([score(plain(pool, rng)) for _ in range(3)]),
            smart=average([score(order(pool, rng)) for _ in range(3)]),
        )
    for sample in (8, 24, 48, 96):
        results["sample"][str(sample or "all")] = average([score(order(music, rng, sample=sample)) for _ in range(2)])
    for label, change in {
        "as shipped": {}, "no album or artist rule": dict(artist=0, album=0), "no neighbours": dict(neighbour=0),
        "neighbours only": dict(tempo=0, key=0, genre=0), "tempo and key only": dict(neighbour=0, genre=0),
    }.items():
        results["weights"][label] = average([score(order(music, rng, w={**WEIGHTS, **change})) for _ in range(3)])
    results["deciles"] = dict(smart=deciles(order(music, rng)), plain=deciles(plain(music, rng)),
                              )
    example = order(scenarios["Random 30 songs"], rng)
    names = "C C# D Eb E F F# G Ab A Bb B".split()
    results["listing"] = [dict(title=s["title"], artist=s["artist"], album=s["album_name"], bpm=s["bpm"] and round(s["bpm"]),
                               key=s["key"] and f"{names[s['key'][0]]}{'m' if s['key'][1] == 'minor' else ''}",
                               genres=sorted(s["genres"])) for s in example]
    json.dump(results, open(out, "w"), indent=1)
    print(json.dumps({k: v for k, v in results.items() if k not in ("listing",) and k != "library"}, indent=1))
    print({k: v for k, v in results["library"].items() if k != "bpm"})

if __name__ == "__main__":
    lab = sys.argv[1]
    main(lab, sys.argv[3] if len(sys.argv) > 3 else os.path.join(lab, "results.json"))
