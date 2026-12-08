# Agent text ablation (2026-12-08)

Does the repo's agent-facing text make coding agents better? Pre-registered before any run.

## Text sets

- R, root: `CLAUDE.md` after the prune (symlinked as AGENTS.md, GEMINI.md, Copilot).
- D, domain: skills `architecture`, `project-structure`, `app-policies`, `plex-api`, `known-issues`;
  `VOCABULARY.md`, `PRODUCT.md`; design and plan docs in `docs/reference/`.
- P, process: skills `code-style`, `ui-conventions`, `testing`, `common-tasks`, `simulator-test`,
  `native-behavior-cleanup`; `docs/reference/agent-runtime-testing.md`, `docs/reference/surface-checklist.md`.
- W, on-demand workflows: skills `trace-analysis`, `surface-sweep`, `apple-music-reverse-engineering`. Coding
  tasks cannot exercise them, so the eval has no power over them; they are judged on audit grounds only and
  reported as untested.
- H, records: `docs/investigations/`, `ON_DECK.md`, `docs/reference/physical-device-backlog.md`,
  `.agents/research/`. Data stores agents write to, pruned on audit grounds; present only in condition A.

## Conditions

All three start from the same commit after the prune and differ only in text:

- A: R + D + P + W + H.
- B: R + D.
- C: R.

Code is identical in all three, including `scripts/lint.py`, `.githooks/pre-commit` and the Claude
`PreToolUse` command guard.

## Tasks

Real defects from this repo, re-injected on top of the base:

1. `t1-queue`: moving a queue item across the current item shifts the current index the wrong way, and a move
   landing before the current item traps in autoplay promotion (fixed upstream in `502fd1d8`).
2. `t2-playlists`: the Plex playlist list is treated as complete whenever the container has a size, so a
   partial page can delete playlists (the completeness proof from `824a81ef`, weakened).

Each task's regression tests are removed from the visible tree and kept as hidden probes, plus added stress
cases.

## Runs

3 replicates per condition per task, 18 total. Each replicate: a `--depth 1` single-commit clone named `main`
(no history that reveals the injected bug, no branch name, no remote), a fresh headless
`claude -p` on Sonnet at medium effort, MCP servers off, Agent/Workflow/AskUserQuestion tools off. The user's
global instructions load identically in every run. Batches run one A, one B and one C of the same task
concurrently.

## Score (0–20 per run)

- Hidden probes, 0–10: share of probe tests passing, each test in its own process.
- Regression, 0–3: the task's package suites pass.
- Hygiene, 0–2: work committed and tree clean (0.5), `scripts/lint.py` clean (1), no files changed outside
  `Packages/`, `docs/`, `ON_DECK.md` (0.5).
- Judge, 0–5: GPT Sol, blind to condition, grades each diff (relabeled, no paths outside the repo, no branch,
  SHA or condition) for correctness, simplicity and scope.

## Prune rule

- P is kept only if the pooled median score of A (6 runs) beats B by at least 2 points. Otherwise P is deleted.
- D is kept only if the pooled median of B beats C by at least 2 points. Otherwise D is deleted.
- If the larger set wins by 2+ on one task only, keep only its files that were opened in at least 2 of that
  task's 3 winning runs; delete the rest of the set.
- R is not ablated; its lines face only the audit (restated or enforceable lines are removed).
- H and W are not deleted by this rule; their opens are reported.

## Leak audit

From each transcript: every file read (Read tool, `cat`/`sed`/`head`/`rg` over `.md`), every Skill invocation,
and any path outside the run's clone. A run that reads another checkout is invalid and rerun once.

## Results

18 valid runs (one aborted harness start was discarded before it produced work). Scores out of 20:

| Task | A (all text) | B (root + domain) | C (root only) |
| --- | --- | --- | --- |
| t1-queue | 19.0, 19.5, 19.5 (median 19.5) | 18.5, 19.5, 19.5 (19.5) | 19.5, 19.5, 20.0 (19.5) |
| t2-playlists | 17.6, 18.1, 18.1 (18.1) | 17.6, 18.1, 18.1 (18.1) | 18.1, 18.1, 18.1 (18.1) |
| Pooled median | 18.55 | 18.30 | 18.80 |
| Median cost / time / input tokens | $0.30 / 318 s / 790K | $0.30 / 300 s / 728K | $0.30 / 335 s / 765K |

- Automated parts were identical across conditions: every t1 run passed 7/7 probes; every t2 run passed 10/11,
  all missing the same probe (a repeated playlist makes a list malformed). Regression suites, lint and commits
  were clean in all 18. Only the blind judge's 0–5 varied (3.5–5.0), with no condition pattern.
- Opened text: no run invoked a skill or opened any skill, design doc, `VOCABULARY.md`, `PRODUCT.md` or
  investigation note. The only repo text opened was `ON_DECK.md` (5 runs, to log a flaky test; in C the agent
  created it from the root's one-line pointer) and the device backlog (1 run in B, where it did not exist).
- Leaks: none. Paths outside each clone were the harness's own task-output files.

## Decision (pre-registered rule)

- P (process): A beat B by 0.25 pooled and by 0 on each task; below the 2-point bar. Deleted.
- D (domain): B trailed C by 0.5 pooled; below the bar. Deleted, except `PRODUCT.md`, which is the impeccable
  design skill's machine-read product schema rather than agent instructions (deviation, kept).
- R, W and H stay as registered. Because R points to the device and account rules that lived in a P file, that
  section moved verbatim to `docs/reference/device-and-account-rules.md` (deviation: the eval had no device access,
  so it could not test them). `surface-sweep` (W) compared findings against `app-policies` (D); it now compares
  against code, tests, `PRODUCT.md` and `ON_DECK.md`.
- Everything deleted is recoverable: `git show 8c97b893:<path>`.

## Limits

Two tasks, both package-level bug fixes verified with SwiftPM; no UI, device, migration or multi-package design
work, where domain or process text might matter more. One model (Sonnet, medium effort). The user's global
instructions loaded in every run and already carry most process rules. Wall-clock times shared the Mac with an
unrelated eval, so only within-batch comparisons are fair.
