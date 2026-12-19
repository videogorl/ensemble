# Ensemble TestFlight releases

Push a commit containing the TestFlight workflow to `alpha` or `beta`. Promote by
moving the other branch to the **same commit**. A merge or cherry-pick with a
different SHA requests a different build. Neither branch submits to the App Store.

GitHub Actions serializes both branches by commit SHA and checks the branch head
before starting Xcode Cloud or changing groups. Use a commit containing the new
workflow routing on both branches. Older commits run their own release scripts.

| First push | Xcode Cloud archives | Later push of the same SHA |
| --- | --- | --- |
| Alpha | ALPHA builds iOS, macOS and tvOS | Beta adds Beta Testers to the existing iOS and Mac builds only. |
| Beta | BETA builds iOS and macOS | Alpha reuses both and starts ALPHA tvOS for Apple TV only. |

All builds go to INTERNAL Nightly and Alpha Testers. Beta Testers only receive
iOS and Mac builds on a Beta push. Apple may require external TestFlight review.
Neither Beta nor main starts a tvOS archive. Main has no release automation.

## Verify a release

In GitHub Actions, open TestFlight for the push. Check that the success message
includes the intended SHA and run numbers. Check that iOS and Mac retain the
same build IDs across both pushes, and that Beta Testers are absent on tvOS.
Rerunning a job should reuse all matching runs.

If a job times out, check the Cloud run, processing and group assignments.
Rebuild a failed run from its Xcode Cloud overview, then rerun the GitHub job.
If Apple has no queued or existing run, rerunning GitHub will start one.
A stale branch job exits without further promotion.

## Configuration and rollback

Use the GitHub environment `testflight` restricted to branches `alpha` and `beta`,
with `ASC_ISSUER_ID`, `ASC_KEY_ID` and `ASC_PRIVATE_KEY` from the dedicated
App Manager team key in 1Password. Treat anyone able to change release workflows
on those branches as trusted with this team-wide credential.

Use Manual Start with the exact branch `alpha` for ALPHA and ALPHA tvOS,
and `beta` for BETA. Use Ensemble for iOS and Mac and EnsembleTV for tvOS.
Keep all three workflows active with branch-change triggers off. If a branch is
recreated, check its Apple SCM reference ID in the promotion script.

Set the repository variable `TESTFLIGHT_ENABLED` to `true` to enable automation.
To pause, set it to `false` and check for in-flight runs before making changes.
