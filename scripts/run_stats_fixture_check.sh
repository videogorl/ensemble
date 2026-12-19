#!/bin/bash
# Runs the seeded Stats fixture test on one simulator. Needs no account, token or network: a Simulator DEBUG launch
# with -EnsembleAutomationFixture stats (or stats-empty, stats-sparse) and ENSEMBLE_AUTOMATION_MODE=1 in the
# environment (both set by StatsFixtureUITests; the arguments alone showed "Nothing to Show Yet") seeds ~420 days
# of listening across a Plex- and an Apple-Music-shaped source in a throwaway temp store. It never touches the real
# store, Keychain, iCloud, Plex or MusicKit, runs offline, and is compiled out of Release and device builds; the
# reel is silent. Code: AutomationFixture.swift. With hot reload, pass the fixture arguments plus
# ENSEMBLE_AUTOMATION_MODE=1 and the launch-env.json values to Device MCP launch_app.
# Usage: scripts/run_stats_fixture_check.sh <simulator-udid> <derived-data-path> [test-method; default all]
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "Usage: $0 <simulator-udid> <derived-data-path> [test-method; default all]" >&2
  exit 2
fi
udid="$1"
derived_data="$2"
method="${3:-}"

cd "$(dirname "$0")/.."
mkdir -p "$derived_data"
exec python3 scripts/build_serial.py test \
  -workspace Ensemble.xcworkspace -scheme Ensemble \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath "$derived_data" \
  -parallel-testing-enabled NO \
  -only-testing:EnsembleUITests/StatsFixtureUITests${method:+/$method}
