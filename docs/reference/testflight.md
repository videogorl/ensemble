# Ensemble TestFlight releases

Push a commit containing the TestFlight workflow to `alpha` or `beta`. Promote by
moving the other branch to the **same commit**. A merge or cherry-pick with a
different SHA requests a different build. Neither branch submits to the App Store.

1. GitHub Actions serializes both branches by commit SHA. It checks the branch
   head and reuses the matching ALPHA run. If none exists, it starts ALPHA
   directly through Apple's API using the pushed branch and checks the run's SHA.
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

If a job times out, check the Cloud run, processing and group assignments.
Rebuild a failed run from its Xcode Cloud overview, then rerun the GitHub job.
If Apple has no queued or existing run, rerunning GitHub will start one.
A stale branch job exits without further promotion.

## Configuration and rollback

Use the GitHub environment `testflight` restricted to branches `alpha` and `beta`,
with `ASC_ISSUER_ID`, `ASC_KEY_ID` and `ASC_PRIVATE_KEY` from the dedicated
App Manager team key in 1Password. Treat anyone able to change release workflows
on those branches as trusted with this team-wide credential.

For activation, confirm both future release pushes contain the workflow. Set
ALPHA to Manual Start for the exact branches `alpha` and `beta` only.
If a branch is recreated, check its Apple SCM reference ID in the promotion
script. Disable BETA and set the repository variable `TESTFLIGHT_ENABLED` to `true`.

To roll back, pause pushes, set the variable to `false`, and check in-flight
jobs before restoring ALPHA and BETA to branch changes on `alpha` and `beta`
respectively with auto-cancel. Keep the original post-actions.
