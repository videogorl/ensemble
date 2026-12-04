#!/bin/bash
# Runs the seeded Stats fixture test on one simulator. Needs no account, token or network: the app seeds an
# in-memory data set at launch (-EnsembleAutomationFixture stats with ENSEMBLE_AUTOMATION_MODE=1 in the environment,
# both set by StatsFixtureUITests; see docs/reference/agent-runtime-testing.md).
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
