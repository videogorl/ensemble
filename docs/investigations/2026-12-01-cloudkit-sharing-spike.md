# CloudKit zone-sharing spike (two accounts)

2026-12-01. Approved by Felicity the same day. Throwaway app on local branch
`spike/cloudkit-sharing` (`spikes/cloudkit-sharing/`, not merged). It reuses
bundle ID `com.videogorl.cksyncspike` from the
[CKSyncEngine spike](2026-11-17-cksyncengine-spike.md) and uses container
`iCloud.com.videogorl.ensemble` in the Development environment only. Plain
CloudKit calls, no `CKSyncEngine`; one command per launch. The owner was this
Mac on Felicity's iCloud account; the participant was the iPhone SE (iOS 27.2.1)
on a different account, confirmed by comparing user record IDs. All spike zones
(`SpikeShare-A` to `-D`) were deleted afterwards. The question: can "one zone
per playlist" work, with the owner in the private database and participants in
the shared database?

## Results

| Question | Result |
|---|---|
| 1. Owner zone plus zone-wide share | Pass. Saving the zone, root, three items and `CKShare(recordZoneID:)` with `publicPermission = .readWrite` took 1.7 to 3.5 s and returned an `icloud.com/share/…` URL |
| 2. Programmatic accept | Pass. `shareMetadata(for:)` then `accept(_:)` took about 2 s, with no system UI and no `CKSharingSupported`. Metadata: role `publicUser`, `hierarchicalRootRecordID` nil. The zone then appeared in the shared database (owner name = the owner's record ID), and a full fetch returned every record plus the `cloudkit.zoneshare` record |
| 3. Participant add, edit and delete | Pass. One `modifyRecords` added item-4, edited item-1 and deleted item-2. The owner's next fetch showed two changes and one deletion, with `lastModifiedUserRecordID` = the participant |
| 4. Incremental fetch with a saved token | Pass. With no changes, both sides got 0 changes in 0.2 to 0.4 s. After a change, the token fetch returned only that change. Every command ran in a new process, so the archived token survives a relaunch. `moreComing` was always false (zones of at most 6 records) |
| 4. Latency, save to a manual fetch on the other side | Visible at once: an owner save at :18.01 was in the participant's fetch at :18.8. In both directions the only delay was the fetch itself |
| 5. Owner zone after accept (forum 822937) | Pass, not reproduced. After both accepts, the owner's zones and records were intact, and the share's change tag went from 9 to `a` (a participant was added) |
| 6. Conflict | Pass, both directions. The later save with `.ifServerRecordUnchanged` failed with `serverRecordChanged` (14, internal 2004), with `ServerRecord`, `ClientRecord` and `AncestorRecord` in `userInfo`. Editing `serverRecord` and saving again succeeded |
| 7. Owner stops sharing | The zone disappears from the participant's `allRecordZones`. `recordZoneChanges` returns `zoneNotFound` (26, internal 2036) with or without a token. The shared database's `databaseChanges` lists the zone with `reason = .deleted`. The owner's zone and records are unchanged |
| 7. Owner deletes the zone | For the participant, identical to stopping sharing: `zoneNotFound` (26 / 2036) and `databaseChanges` deletion `reason = .deleted`. The owner's own fetch also gets `zoneNotFound` |
| 7. Encrypted-data-reset indication | None. The `userInfo` keys on `zoneNotFound` were `CKErrorDescription, ContainerID, NSDebugDescription, NSLocalizedDescription, NSUnderlyingError, OperationID, RequestUUID, ServerErrorDescription, errorKey`. No `userDeletedZone` was seen. An account data reset was not tried (it would reset Felicity's real account) |
| 8. Push to the participant | Pass. A `CKDatabaseSubscription` on the shared database (content-available) delivered a database notification about 0.4 s after each owner save, with the app in front. The subscription persisted across launches until it was deleted |

## Lessons for the design

- Plain fetch and save with change tokens is enough for one zone per playlist.
  Owner code uses the private database with `CKCurrentUserDefaultName`;
  participant code uses the shared database with the owner's name from
  `allRecordZones` or `databaseChanges`. Record code is otherwise identical.
- The participant cannot tell "owner stopped sharing" from "owner deleted the
  playlist": both give `zoneNotFound` and a database-level deletion with reason
  `.deleted`. Treat both as "no longer shared with you". Take that from a
  `databaseChanges` deletion or a definite `zoneNotFound`, never from a network
  or account error. A zone that is only unreachable never shows up as a deletion.
- A zone-level fetch can't detect removal on its own, because
  `allRecordZones` simply drops the zone. Keep a shared-database token and use
  `databaseChanges` as the signal for zones that are added or removed. The push
  from a database subscription is the trigger.
- A participant's incremental fetch returns its own writes, with
  `lastModifiedUserRecordID` = `__defaultOwner__` (the current user).
  Apply them idempotently by record and change tag.
- The `serverRecordChanged` path behaves the same for owner and participant.
  The standard re-fetch (or `serverRecord`) and retry is enough; no special
  case is needed for shared zones.
- The `cloudkit.zoneshare` record comes back in zone fetches like any other
  record, and its change tag changes when someone joins. The sync layer must
  skip it or route it separately.

## Open

- "Not signed in" was not seen: both devices were signed in, and signing out
  is off limits. The documentation gives `accountStatus = .noAccount` (3) and
  `CKError.notAuthenticated` (9) on calls.
- What a participant sees after an encrypted-data reset, and whether
  `userDeletedZone` (28) or reason `.encryptedDataReset` ever reaches the shared
  database, needs a disposable account. Untested.
- Push delivery to a backgrounded or suspended app on the iPhone, and pushes
  to the owner for participant edits, were not measured.
- Each launch through Device MCP sometimes started a second process with no
  arguments; this is harmless here, but the cause was not investigated.
- `moreComing` and paging were not exercised. A playlist zone of a few
  thousand items should be tested before relying on one fetch per zone.
