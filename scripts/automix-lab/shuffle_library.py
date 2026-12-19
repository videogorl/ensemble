#!/usr/bin/env python3
"""Saves what Smart Shuffle orders by for every track of the Plex music libraries, and every audio playlist.

  PLEX_SERVER_URL=... PLEX_ACCESS_TOKEN=... shuffle_library.py <out-dir>

Writes <out-dir>/tracks.json (ratingKey, title, artist, albumArtist, album, albumKey, genres, duration, file,
section), <out-dir>/playlists.json (title, ratingKeys) and <out-dir>/nearest.json (ratingKey to [[ratingKey,
distance]], Plex's sonically nearest tracks). A track without genres takes its album's, as the app does.
"""
import json, os, sys, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor

BASE, TOKEN = os.environ["PLEX_SERVER_URL"].rstrip("/"), os.environ["PLEX_ACCESS_TOKEN"]

def get(path, **params):
    request = urllib.request.Request(f"{BASE}{path}?{urllib.parse.urlencode(params)}",
                                     headers={"Accept": "application/json", "X-Plex-Token": TOKEN})
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.load(response)["MediaContainer"]

def paged(path, **params):
    start, size = 0, 2000
    while True:
        items = get(path, **params, **{"X-Plex-Container-Start": start, "X-Plex-Container-Size": size}).get("Metadata", [])
        yield from items
        if len(items) < size:
            return
        start += size

def nearest(rating_key, limit=100):
    try:
        found = get(f"/library/metadata/{rating_key}/nearest", limit=limit, maxDistance=1.0).get("Metadata", [])
        return rating_key, [[n["ratingKey"], round(n["distance"], 4)] for n in found]
    except OSError:
        return rating_key, None

def tags(item):
    return [g["tag"] for g in item.get("Genre", [])]

def main(out_dir):
    tracks = []
    for section in get("/library/sections").get("Directory", []):
        if section.get("type") != "artist":
            continue
        albums = {a["ratingKey"]: tags(a) for a in paged(f"/library/sections/{section['key']}/all", type=9)}
        for t in paged(f"/library/sections/{section['key']}/all", type=10):
            part = (t.get("Media") or [{}])[0].get("Part", [{}])[0]
            tracks.append({
                "ratingKey": t["ratingKey"], "title": t.get("title"),
                "artist": t.get("originalTitle") or t.get("grandparentTitle"), "albumArtist": t.get("grandparentTitle"),
                "album": t.get("parentTitle"), "albumKey": t.get("parentRatingKey"),
                "genres": tags(t) or albums.get(t.get("parentRatingKey"), []),
                "duration": t.get("duration", 0) / 1000, "file": part.get("file"), "section": section["title"],
            })
    playlists = [{"title": p["title"], "ratingKeys": [i["ratingKey"] for i in paged(f"/playlists/{p['ratingKey']}/items")]}
                 for p in paged("/playlists", playlistType="audio")]
    json.dump(tracks, open(os.path.join(out_dir, "tracks.json"), "w"))
    json.dump(playlists, open(os.path.join(out_dir, "playlists.json"), "w"))
    with ThreadPoolExecutor(6) as pool:
        near = dict(pool.map(nearest, [t["ratingKey"] for t in tracks if t["section"] != "Audiobooks"]))
    json.dump(near, open(os.path.join(out_dir, "nearest.json"), "w"))
    print(len(tracks), "tracks,", len(playlists), "playlists,", sum(1 for v in near.values() if v), "with neighbours")

if __name__ == "__main__":
    main(sys.argv[1])
