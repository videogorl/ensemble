# CKSyncEngine and encrypted fields spike

2026-11-17. Approved by Felicity the same day. Throwaway app on local branch
`spike/cksyncengine` (`6bdd8d80`, not merged), bundle ID
`com.videogorl.cksyncspike`, container `iCloud.com.videogorl.ensemble`,
Development environment only, in a spike zone (`SpikeSettings`) that was
deleted afterwards. Devices: this Mac and the Living Room TV (Apple TV 4K
2nd gen, tvOS 27.2.1), both on Felicity's iCloud account. Informs
[web-client-design.md](../reference/web-client-design.md) section 4 and
[apple-tv-design.md](../reference/apple-tv-design.md).

## Results

| Question | Result |
|---|---|
| Is `CKSyncEngine` worth it for about eight records? | Yes. About 250 lines gave the zone, subscription, change tokens, retries and account events. Explicit fetches on foreground are still needed |
| Mac to TV latency, apps in front | 1.0 to 1.5 s over four samples; a fetch on launch took 0.2 to 0.7 s |
| TV to Mac latency | Erratic: 2.8, 25, 35, 52 and 62 s, and twice no fetch for about 4 minutes. Suspected App Nap or throttled development pushes; untested |
| Conflicts | `serverRecordChanged` fired on both devices; a newest-`modifiedAt` merge resolved it. Only natural conflicts were seen; a forced offline edit did not work because a push still triggers a fetch |
| Saved engine state | 3 to 5 KB, saved on each update. After a relaunch, or a `kill -9` on the Mac, the next fetch returned no changes, so no full refetch |
| Encrypted fields, macOS and tvOS | `encryptedValues` written on either device were read back exactly on the other |
| Encrypted fields, iOS | Not tested: no iOS simulator was signed in to iCloud |
| Encrypted fields, web | Not tested in a browser. CloudKit JS has no `encryptedValues`, and Apple forum threads 689463, 684385 and 839408 report it cannot read them |

## Lessons for the migration

- tvOS receives no CloudKit pushes unless `UIBackgroundModes` includes
  `remote-notification` as a real Info.plist entry; the generated
  `INFOPLIST_KEY_` form did not work. macOS needs
  `com.apple.developer.aps-environment`.
- A new bundle ID got "Invalid bundle ID for container" on the Mac for about
  10 minutes, until the first tvOS write succeeded. Expect this once per new
  target.
- With automatic sync off, a quick exit lost a queued edit. Keep an app-side
  set of unsent changes rather than relying on the engine's queue alone.
- `sendChanges()` throws a partial failure that is also delivered as an
  event; handle it once.

## Open

- The web check needs Felicity signed in to icloud.developer.apple.com in the
  T3 browser; the Mac spike can recreate the test record with
  `-writeSecret 1 -sendNow 1`. The documentation already points to "not
  readable", which matches the web-client design.
- Encrypted fields work on tvOS, so the TV could receive a credential through
  CloudKit without an approval step. Whether to do that is a decision for
  Felicity; the current design gives each device its own sign-in.
