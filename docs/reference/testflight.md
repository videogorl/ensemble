# Ensemble TestFlight releases

Push a commit containing the TestFlight workflow to `alpha` or `beta`. Promote by
moving the other branch to the **same commit**. A merge or cherry-pick with a
different SHA requests a different build. Neither branch submits to the App Store.

1. GitHub Actions checks the branch head and looks for that SHA in the ALPHA
   Xcode Cloud workflow. On a miss it creates one lightweight `testflight-<full SHA>`
   tag. Concurrent pushes can only create that ref once. Keep the tag for retries.
2. ALPHA archives iOS and macOS with Ensemble and tvOS with EnsembleTV. Its
   TestFlight post-actions add INTERNAL Nightly and Alpha Testers on each platform.
3. The Beta job adds Beta Testers to those same builds. Rerunning it fills in
   missing assignments. An Alpha push never removes access. Apple may still
   require TestFlight review before external testers can install.

## Verify a release

In GitHub Actions, open TestFlight for the push. Check that the success message
includes the intended SHA and Xcode Cloud run number. For the same SHA on both
branches, expect one Xcode Cloud run and unchanged build IDs on each platform,
with the additional group visible in TestFlight after Beta.

If a job times out, inspect the tag, Cloud run, processing and group assignments.
If the run failed, rebuild the same tag in Xcode Cloud. If a tag exists without
a run, start ALPHA manually on that tag after checking for queued work. Rerun
the GitHub job after recovery. A stale branch job exits without further promotion.

## Configuration and rollback

Use the GitHub environment `testflight` restricted to branches `alpha` and `beta`,
with `ASC_ISSUER_ID`, `ASC_KEY_ID` and `ASC_PRIVATE_KEY` from the dedicated
App Manager team key in 1Password. Treat anyone able to change release workflows
on those branches as trusted with this team-wide credential.

For activation, confirm both future release pushes contain the workflow. Set
ALPHA to tag changes with prefix `testflight-` only, without auto-cancel.
Disable the separate BETA trigger. Set the repository variable
`TESTFLIGHT_ENABLED` to `true`. The existing `build-*` tags must never match.

To roll back, pause pushes, set the variable to `false`, and check in-flight
jobs before restoring ALPHA and BETA to branch changes on `alpha` and `beta`
respectively with auto-cancel. Keep the original post-actions.
