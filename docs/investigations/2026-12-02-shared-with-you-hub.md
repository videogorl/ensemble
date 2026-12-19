# Shared with You Feed hub, 2026-12-02

Branch `feat/shared-with-you-hub` (`d63ec3c0`, `783db272`, `ed9344ff`).

## Physical check, iPhone 16 Pro

Build 0.4.0 `202612021644.7832`, installed with `devicectl` and confirmed by
`device info apps`. Read through Device MCP's accessibility tree and OCR; no
playback started.

- The first launch logged `SHARED_WITH_YOU: links=0 matched=0`. Settings ›
  Apps › Messages › Shared with You had Automatic Sharing on but the Ensemble
  switch off, so iOS gives the app nothing until the person turns it on there.
- After Felicity turned it on, a relaunch logged `links=0` at start, then
  `links=2 matched=2` once the highlight center loaded.
- Feed showed "Shared with You" third, after Recently Added and Recently
  Played, with "My TV and You" (VAST) and "Itty Bitty" (Ashnikko). Under each,
  the system attribution pill read "From Lula" and "From Wifey".
- Both surfaced links were ones Felicity received; none she sent appeared.

## Simulator check, iPhone 17 Pro Max

Links injected with `ENSEMBLE_AUTOMATION_SHARED_WITH_YOU_URLS` (no sender, so
no pill): the section was the third hub, held the two matching albums in
order and dropped an unmatched link; a card opened its album; the Feed editor
listed the section.

## Signing

The new `com.apple.developer.shared-with-you` entitlement failed signed Mac
and device builds until a build with `-allowProvisioningUpdates` added the
capability to the App ID (approved by Felicity, 2026-12-02).
