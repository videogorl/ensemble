# Rehearse an iPhone upgrade

Use a **fresh, shut-down iPhone simulator signed out of iCloud**. In Xcode, open Window → Devices and
Simulators → Simulators, create an iPhone, and copy its identifier. Use a new simulator for each run.
Keep older apps away from newer stores, including shared app groups.

## Run from the repository root

Minibar has the prerequisites. Other Macs need Xcode, Python 3.11+, Device MCP Pro running
from Applications, and the shared `~/.t3/bin/device-lock` helper. Replace the example placeholder with the simulator UUID.

```sh
python3 scripts/rehearse_upgrade.py --device YOUR-SIMULATOR-UUID --from v0.3.0 --to HEAD
```

1. The script prints a temporary run directory and builds each committed revision in a disposable
   local clone. It ignores uncommitted changes. Look in `old/build.log` or `new/build.log` for build errors.
2. In Device MCP, open the named simulator. In Ensemble choose Add Source → Plex → Sign in with Plex.
   Link at [plex.tv/link](https://plex.tv/link) with an authorized test account. Allow local networking
   if prompted. Select one stable library with playlists, then tap Add Account.
3. Wait for sync to finish, open a playlist, and download a short Plex track. Check Downloads, return to
   Feed and press Return in Terminal. Keep the simulator reserved for this run. The lock lasts 45 minutes.
4. Let the script finish. It relaunches the old app, installs the candidate over it, checks the migrated
   store, requests a full refresh and checks another launch. It shuts down the simulator and leaves the
   candidate installed. The harness accepts the English “Open in Ensemble?” prompt for the refresh.
   The linked account and downloaded track stay on the simulator until you remove it in Xcode.

For a signed-out check, add `--local-only`. In 0.3.0 tap Profile → Settings, choose a different accent
color, tap Done and press Return. This only checks local settings, store migration and launches.

## Read the result

Open `report.json` under the printed directory. The report includes exact builds, Core Data models,
counts and fingerprints. It compares source and library identities, ordered playlist tracks, downloaded
audio bytes, Plex client identity, tabs and any saved accent. No token or library titles are needed in
the report.

- **PASS** means the checked data matched. Review `untested` for missing baseline coverage.
- **REVIEW** names differences. Compare upgrade and relaunch to distinguish migration from changes
  after refresh. A changing live library can legitimately produce differences.
- **INCOMPLETE** means a check did not finish. To resume, use the original simulator and a run
  directory containing either the old installation record or the saved `upgrade` snapshot.
  Repeat `--local-only` if used. Recovery checks the installed build and never reinstalls the old app.

```sh
python3 scripts/rehearse_upgrade.py --device YOUR-SIMULATOR-UUID --reuse /absolute/run/directory --resume
```

If installation finished without an upgrade snapshot, start over on a fresh simulator. Omit
`--resume` to reuse both builds on a fresh simulator. Keep the original build folders available
because reused runs link to them. Archive the release simulator app, build metadata and Xcode
version outside the temporary directory if you plan to reuse them after a toolchain update.

The offline flag simulates the app's network state. It does not block all network traffic. The full
refresh check observes the completion log and library timestamps. It cannot establish success for
every remote playlist. Audio hashes check the downloaded files, not playback.

## Release checks

Run `swift test --package-path Packages/EnsemblePersistence --filter CoreDataMigrationTests` on the
candidate too. For 0.3.0 → 0.4.0 the model-11 test covers duplicate membership repair.

Keep a physical test phone on the shipping App Store version before the next beta cycle. Install
TestFlight over it without uninstalling and check offline playback, production iCloud and sharing
separately under the [device and account rules](device-and-account-rules.md).
