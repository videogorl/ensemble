# CloudKit record-hierarchy sharing spike (two accounts)

2026-12-02. Follow-up to the [zone-wide sharing spike](2026-12-01-cloudkit-sharing-spike.md)
for the Shared Playlists design in section 7.2. The throwaway app is
`spikes/cloudkit-sharing/` on `spike/cloudkit-sharing`. It uses
`com.videogorl.cksyncspike` and the Development environment of
`iCloud.com.videogorl.ensemble`. The Mac is the owner and the physical iPhone SE
is the participant. Each launch runs one command and exits. The Mac runs the
signed app executable directly. The iPhone build is installed with
`devicectl`, launched by UDID with Device MCP, and its results file is read
through Device MCP. Both builds use `scripts/build_serial.py`.

The harness creates and accesses its own `SpikeShare-H1` through
`SpikeShare-H7` zones. It uses `CKShare(rootRecord:)`, a separate sharing
mode per case, and independent zone and database change cursors. The owner
looks an invited participant up by their CloudKit user record ID. The spike
passes that ID and each share's <link> between the test app containers in
private input files. The logs record operation timings, record names and
counts, and CloudKit error domains and codes. Account IDs are abbreviated.

The worker that wrote the harness hit a usage limit after the first cases; the
lead finished the run from the same harness and logs. Cases run: an invited
edit share (`H1`), an invited edit share whose songs had no parent (`H2`), and
a link share, view only, whose songs were parented after sharing (`H7`). Not
run: an invited view-only share (the link share covered view-only writes), a
3,000-song playlist, and a link share with edit access. All spike zones were
deleted afterwards and both accounts listed zero `SpikeShare-` zones.

## Results

| Question | Result |
|---|---|
| Share save with parented songs | Saving a song with `parent` = root advances the root's change tag (3 to 4 after three parented songs; unchanged at 3 when the songs had no parent). `modifyRecords([root, share], atomically: true)` with the root as first saved failed with `serverRecordChanged` (14, internal 2004). With the root fetched after the songs, it succeeded in 1.2 s |
| What the participant receives | Only the root, the share and records whose `parent` is the root. With unparented songs the participant got root and share only; after the owner set the parents, the three songs arrived on the next token fetch |
| Accept | `shareMetadata(for:)` then `accept(_:)`, 1.7 to 2.2 s, no system UI. `hierarchicalRootRecordID` is the root. Invited role `privateUser` (3); link joiner `publicUser` (4). In the shared database the zone's `share` is nil; the share is reached through the root's `share` reference |
| Editor (invited, read-write) | Add a parented song, edit a song, rename the root and delete a song all succeed, and the owner's next fetch shows them. Adding a song without a parent fails with `permissionFailure` (10, internal 2007) |
| Editor deletes the root | Refused. With songs under it: `referenceViolation` (31, internal 2025). With none: `permissionFailure` (10, internal 2007). The owner's root is unchanged in both cases |
| View-only participant | Add and edit fail with `permissionFailure` (10 / 2007); root delete fails with 31 / 2025 |
| Participant leaves | Deleting the share record in the shared database succeeds (0.9 s). The zone leaves `allRecordZones`, `databaseChanges` lists it deleted with reason `.deleted`, and a zone fetch returns `zoneNotFound` (26 / 2036). The owner's share drops to one participant; root and songs are intact. Accepting the same link again works |
| Owner stops sharing | The owner's root has `share` = nil and the songs stay. The participant sees a database deletion (`.deleted`) and `zoneNotFound` |
| Owner removes the participant | For the participant, identical to the owner stopping sharing |
| Push | A `CKDatabaseSubscription` on the shared database delivered about 0.4 s after an owner edit |

## Lessons for the design

- Parent every song at creation; unparented songs are invisible to participants.
- A cached root goes stale on every add, by anyone. Fetch the root immediately
  before any root save (share, rename) and retry once on `serverRecordChanged`.
- A participant cannot delete the root. Treat both 31 and 10 as "not allowed",
  never as "gone".
- Leaving, being removed and the owner stopping sharing are indistinguishable
  to the participant apart from who started it: database deletion plus
  `zoneNotFound`.
- Find the share through the root's `share` reference, never the zone's.
