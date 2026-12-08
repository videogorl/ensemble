# App Intents design

Status: phases 1 to 3 (iOS intents, entities, App Shortcuts) and phase 5 (the
Mac) are built under `Ensemble/App/AppIntents/`. Phase 4, Siri AI audio
schemas, was built and withdrawn on 2026-11-12 (parked on
`parked/siri-ai-audio-schemas`; see
`docs/investigations/2026-11-12-siri-ai-audio-schemas.md`). Phase 6 is deferred.

## Invariants

- Entity type names and id formats are persisted by users' saved shortcuts;
  never change them.
- Don't reintroduce the Siri AI audio schemas without a new decision: Siri AI
  did not route to the add intent and created Apple Music playlists instead.
  The SiriKit extension stays the play path on Siri AI phones.
- Intents mutate through the existing view-model and mutation paths, not new
  sync code.

## Open items

- Play Genre is deferred: the genre loader is not in Core.
- Widgets and Control Center (phase 6) are deferred; Siri AI add/station needs
  a later API and routing decision.
- Whether SiriKit and App Intents phrases conflict on Siri AI phones is untested.

Full design as of 1ba84358: git show 1ba84358:docs/reference/app-intents-design.md
