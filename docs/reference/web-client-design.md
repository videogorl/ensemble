# Web client and CloudKit settings design

Status: the native move of synced settings to a CloudKit custom zone
(`CKSyncEngine`) is built; the browser client itself is unimplemented and
waits for Felicity to say start.

## Decisions (Felicity, 2026-11-10 to 2026-11-17)

- Static single-page app in `web/` in this repository, Svelte, Cloudflare
  Pages at `ensemble.videogorl.app`; no backend beyond one small Worker for
  Apple Music. It talks to CloudKit JS for settings and Plex directly.
- Settings sync through CloudKit, including accounts, servers and libraries,
  without tokens.

## Invariants

- No credential, token, password or secret ever goes in the CloudKit settings
  payload. A new device gets its own token, e.g. by approving a Plex PIN from
  a signed-in device (`PUT https://plex.tv/api/v2/pins/link`).
- An empty value is written as an explicit empty payload, never a deleted
  record. A missing record means "not migrated yet" and a failed fetch means
  "unknown"; neither ever clears a local setting, profile or visibility value.
- Writes use the server change tag; on `serverRecordChanged`, re-read, merge
  and retry. Settings with a merge function keep it; the rest are whole-value
  last-writer-wins.

## Open items

- Browser client: sign-in, browse/search, playback/queue, hosting, and the
  CloudKit web contract.
- Offline downloads in the installed web app, copying music to devices, and
  later web/device format decisions.

Full design as of 1ba84358: git show 1ba84358:docs/reference/web-client-design.md
