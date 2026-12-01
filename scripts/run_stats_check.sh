#!/bin/bash
# Runs the Stats walkthrough UI test on one simulator, signed in to Plex by the DEBUG launch hook.
# Usage: ENSEMBLE_AUTOMATION_PLEX_TOKEN=<token> scripts/run_stats_check.sh <simulator-udid> <derived-data-path>
# The token comes from the caller's environment (for example `op run`); this script never reads or prints it.
# Everything the test reads (hero numbers, top names) lands in <derived-data-path>/stats-report.txt.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: ENSEMBLE_AUTOMATION_PLEX_TOKEN=<token> $0 <simulator-udid> <derived-data-path>" >&2
  exit 2
fi
udid="$1"
derived_data="$2"
: "${ENSEMBLE_AUTOMATION_PLEX_TOKEN:?Set ENSEMBLE_AUTOMATION_PLEX_TOKEN in the environment (the test skips without it)}"

cd "$(dirname "$0")/.."
mkdir -p "$derived_data"
report="$(cd "$derived_data" && pwd)/stats-report.txt"
echo "Report file: $report" >&2
# xcodebuild passes TEST_RUNNER_-prefixed variables to the test runner without the prefix.
export TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN="$ENSEMBLE_AUTOMATION_PLEX_TOKEN"
export TEST_RUNNER_ENSEMBLE_STATS_LOG="$report"
exec python3 scripts/build_serial.py test \
  -workspace Ensemble.xcworkspace -scheme Ensemble \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath "$derived_data" \
  -parallel-testing-enabled NO \
  -only-testing:EnsembleUITests/StatsUITests/testStatsScreensWalkthrough
