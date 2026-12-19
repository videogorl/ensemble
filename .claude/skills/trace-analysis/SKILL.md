---
name: trace-analysis
description: "Load when a user provides an Instruments .trace bundle and wants performance, hang, lifecycle, thermal, or timeline analysis. Use the bundled script to export xctrace tables, summarize run windows, and correlate trace timestamps with session logs."
---

# Trace Analysis

Run `python3 .claude/skills/trace-analysis/scripts/analyze_trace.py --help`, then
`analyze_trace.py /absolute/path/to/session.trace --run latest`. Add
`--include-time-profile` for CPU sampling (slower) and `--symbol` for a narrower
subsystem. Correlate its wall-clock timestamps with the user's session log.

- Empty hang tables don't mean the app was smooth, only that Instruments recorded
  no qualifying hang. Treat repeated shorter samples in audio, download,
  database, SwiftUI or UIKit paths as real contention.
- If `open.creq` reports unsupported types or topology warnings, exports may
  still work even when the Instruments UI is unreliable.
- Always state which findings came from the trace and which from the app log.
