#!/usr/bin/env python3
"""Per-transition sampled main-thread ms in [tabChanged-0.15s, tabChanged+1.0s] and
selection-overlapping potential hangs, matching the 2026-10-01 protocol.
usage: parse_capture.py <capture dir> ... ; writes <dir>/metrics.json, prints summary."""
import json, sys, re, subprocess, datetime as dt
import xml.etree.ElementTree as ET

def export(trace, xpath, out):
    with open(out, "w") as f:
        subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", xpath], stdout=f, check=True)

def parse_date(s):
    return dt.datetime.fromisoformat(s)

def rows(path):
    ids = {}
    for _, el in ET.iterparse(path, events=("end",)):
        if el.tag != "row":
            continue
        vals = {}
        for child in el:
            if "ref" in child.attrib:
                vals[child.tag] = ids[child.attrib["ref"]]
            else:
                vals[child.tag] = (child.text, child.attrib.get("fmt"))
                if "id" in child.attrib:
                    ids[child.attrib["id"]] = vals[child.tag]
            # register nested ids too (thread contains tid/process)
            for sub in child.iter():
                if sub is not child and "id" in sub.attrib:
                    ids[sub.attrib["id"]] = (sub.text, sub.attrib.get("fmt"))
        yield vals
        el.clear()

def main(d):
    trace = f"{d}/capture.trace"
    subprocess.run(f"xcrun xctrace export --input {trace} --toc > {d}/toc.xml", shell=True, check=True)
    tocxml = open(f"{d}/toc.xml").read()
    start = parse_date(re.search(r"<start-date>([^<]+)</start-date>", tocxml).group(1))
    export(trace, '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]', f"{d}/time-profile.xml")
    export(trace, '/trace-toc/run[@number="1"]/data/table[@schema="potential-hangs"]', f"{d}/potential-hangs.xml")
    samples = []
    for r in rows(f"{d}/time-profile.xml"):
        th = r.get("thread", (None, ""))[1] or ""
        if not th.startswith("Main Thread"):
            continue
        samples.append((int(r["sample-time"][0]) / 1e9, int(r["weight"][0]) / 1e6))
    hangs = []
    for r in rows(f"{d}/potential-hangs.xml"):
        hangs.append({"start_s": int(r["start-time"][0]) / 1e9, "duration_ms": int(r["duration"][0]) / 1e6,
                      "type": (r.get("hang-type") or (None, None))[1]})
    events = []
    for line in open(f"{d}/journey.ndjson"):
        try:
            e = json.loads(line)
        except Exception:
            continue
        m = e.get("eventMessage", "")
        if "event=tabChanged" not in m:
            continue
        t = dt.datetime.strptime(e["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z")
        frm = re.search(r"from=(\S+)", m).group(1); to = re.search(r"to=(\S+)", m).group(1)
        off = (t - start).total_seconds()
        if off < 0:
            continue  # launch-time start-surface change, before recording
        events.append((t, off, frm, to))
    # the launch surface counts as visited, so only the first visit to the other surface is cold
    seen = {events[0][2]} if events else set(); out = []
    for t, off, frm, to in events:
        phase = "warm" if to in seen else "cold"
        seen.add(to)
        ms = sum(w for s, w in samples if off - 0.15 <= s <= off + 1.0)
        ov = [h for h in hangs if (h["start_s"] <= off <= h["start_s"] + h["duration_ms"] / 1000) or (off <= h["start_s"] <= off + 0.1)]
        out.append({"time": t.isoformat(), "offset_s": round(off, 3), "from": frm, "to": to, "phase": phase,
                    "sampled_main_ms": round(ms, 1), "selection_overlapping_potential_hangs": ov})
    res = {"trace_start": start.isoformat(), "main_thread_samples": len(samples), "transitions": out, "all_potential_hangs": hangs}
    json.dump(res, open(f"{d}/metrics.json", "w"), indent=1)
    return res

if __name__ == "__main__":
    for d in sys.argv[1:]:
        r = main(d)
        print(d.rsplit("/", 1)[-1], "samples", r["main_thread_samples"], "hangs", len(r["all_potential_hangs"]))
        for t in r["transitions"]:
            print(f'  {t["offset_s"]:7.3f} {t["from"]:>8}->{t["to"]:<8} {t["phase"]:5} {t["sampled_main_ms"]:6.1f} ms  hangs={[round(h["duration_ms"]) for h in t["selection_overlapping_potential_hangs"]]}')
