# Ensemble

Native Plex and Apple Music player for iPhone, iPad, Mac, Apple TV and Apple Watch. Floors live in each
`Package.swift` and the Xcode project. Your global instructions still apply; this file adds only what is
specific to Ensemble.

## Checks that run for you

- `python3 scripts/lint.py` runs before every commit (`git config core.hooksPath .githooks` once per
  clone). Each failure names its fix.
- Global `xcodebuild`/`xcrun` shims enforce `ONLY_ACTIVE_ARCH=YES`, RAM-scaled `-jobs`, cross-worktree
  compilation caching, warm per-worktree DerivedData, a 15-minute build timeout, and block unsafe simulator
  shortcuts across every harness; a Claude hook also blocks bare `xcodebuild` and `simctl` driving. Build
  with `python3 scripts/build_serial.py -workspace Ensemble.xcworkspace <arguments>` (which enforces
  `-workspace`); drive simulators with Device MCP.
- Package checks: `python3 scripts/package_test.py <Package> --filter <Tests>` (low priority, 4 jobs, one run at a
  time across worktrees).
- Simulator hot reload: `python3 scripts/hot_reload.py --help`.
- While iterating, build only the platform you are changing. Compile the others once, before merge, on Bigmac:
  `python3 scripts/remote_compile.py [macos] [ios] [tvos] [watchos]` (unsigned; it proves they compile, not that they run).
- UI tests: `build-for-testing` once, then `test-without-building` for every rerun until the code changes.

## Judgment

- Never infer a deletion from a missing, failed, partial or malformed remote response; only a response
  that proves it is complete may remove anything. Protect persisted user data.
- Memory: no 2 GB device is a target, but keep reads paged and caches bounded.
- Direct file streams and universal transcode are both valid Plex paths; never disable either as a broad
  workaround.
- Tests: add none by default. Add one focused regression test only for a reproduced bug or a new
  non-trivial contract that existing coverage doesn't protect.
- "Verified" means exercised on the physical iPhone. Proceed on simulator evidence and owe the rest in
  `docs/reference/physical-device-backlog.md`. Before driving a physical device or a signed-in account,
  read `docs/reference/device-and-account-rules.md`.
- Runtime evidence counts only for the build you just made: on macOS launch the built `.app` and check
  the process path and build version; on devices check the installed version.
- Plex credentials come from 1Password or `request_secret`, never `.env`. On Minibar, if the saved server
  address fails, try `127.0.0.1`.
- Side findings go in `ON_DECK.md` (format at its top).

## Changelog

After a user-facing fix or feature (not advice, investigations, agent guidance or tooling), add a short
user-facing bullet to the page titled exactly `{{future}}` in the
[Ensemble changelog](https://app.notion.com/p/videogorl/3351906996c0807780f8cbb9db0709f2?v=3ea1906996c080558d1f000c28aab9d0&source=copy_link),
under `Bug fixes`, `Changes` or `New Features`, ending with `GitHub ↗` linked to the PR (or the commit
until a PR exists). Update the same bullet as the work changes, then read the page back. If Notion is
unavailable, report the pending entry.
