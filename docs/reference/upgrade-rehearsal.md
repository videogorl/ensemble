# Rehearse an iPhone upgrade

For each release, check the database first, then install the candidate over the previous release on a
fresh, dedicated simulator. Keep production checks separate. Record the source tag, candidate commit,
both build numbers, OS, baseline, results and gaps in the release notes for the test run.

## Database check

Run `swift test --package-path Packages/EnsemblePersistence --filter CoreDataMigrationTests` on the candidate.
For 0.3.0 → 0.4.0 the model-11 test opens a legacy store with the current model (14) and checks playlist
membership repair. Each new storage upgrade needs coverage starting at the last shipped model.

## Install over the old app

1. Start with a fresh simulator, signed out of iCloud. Follow the Device Testing skill for locking,
   booting by UDID with Device MCP and cleanup. Never run older code against a newer app or shared
   group container. Use another fresh simulator for each repeat.
2. Use the previous release's saved simulator app, or build from its tag (initially `v0.3.0`) in an
   isolated checkout. Run the current project's `scripts/build_serial.py` from each source root with
   `-workspace Ensemble.xcworkspace -scheme Ensemble -destination 'generic/platform=iOS Simulator' build`.
   Copy the built app aside before the next build. Record each app's Info.plist version and build,
   source commit and Xcode version. Both apps must use `com.videogorl.ensemble` and
   `group.com.videogorl.ensemble`. Keep a simulator build with each release for future runs.
3. Install and launch the old app through Device MCP. Verify the installed version. Use an authorized
   Plex test account with a stable library. Let sync finish. Record library counts, a playlist's ordered
   tracks including repeats, a local preference and a downloaded Plex track. Quit and reopen the app
   to confirm the baseline persists. Skip the automation fixture that resets its store on launch.
4. Quit the app. Install the candidate on the **same UDID without uninstalling**. Verify the new build.
   For the first launch, make the test Plex server unreachable from the simulator if possible. Check
   sign-in, counts, order, preference and offline playback before a resync can mask loss. If connectivity
   cannot be isolated, mark the pre-sync check unverified.
5. Restore connectivity, sync, quit and reopen. Pass when the baseline still matches, the app opens
   without repeating setup or migration, and the downloaded track still plays. Record any intentional
   differences. Release the simulator lock and verify shutdown. Keep credentials and containers out of Git.

## Production check

Before rolling out, use a test phone still on the shipping App Store version, or a clean test phone
while that version remains available. Follow [device and account rules](device-and-account-rules.md).
Repeat the baseline and install the TestFlight candidate in place. Verify production iCloud sync
and sharing separately. A simulator build cannot establish distribution signing or production behavior.
Reserve one device on the shipping version before the next beta cycle if this check matters.
