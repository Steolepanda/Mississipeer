---
id: DEC-0001
status: accepted
date: 2026-09-25
---

# DEC-0001 — Documentation-first handoff with an automated structural check

## Context

The contract for how work is handed off lived in one long `PROJECT_STATUS.md`
that mixed the current operational state with six weeks of defect history, while
architecture and user behaviour were described only in `Mississipeer/README.md`.
A reader could not tell which statements were current, which were history, or
which documentation a source change obliged them to update.

## Decision

Adopt a documentation-first handoff:

- `AGENTS.md` holds the engineering constraints and the per-session loop.
- `wiki/` is the durable memory: a **short** `CURRENT_STATE.md` for the
  operational handoff, `PROJECT_MAP.md` as source map plus source-to-docs
  ownership map, `architecture/overview.md`, per-subsystem pages, manual pages,
  roadmap, changelog, decision records, and evidence pages.
- Detailed history belongs in the changelog and evidence pages, not in the
  status page.
- `scripts/verify-docs` checks all maintained Markdown links and anchors,
  decision IDs and registry targets, and historical fixture hashes. It runs in
  CI and in the release runbook's automated gate step.

## Consequences

- `PROJECT_STATUS.md`, `Mississipeer/README.md`, `Mississipeer/ROADMAP.md`, and
  `local-test-installation.md` become short pointers; their content is migrated.
- Every architecture, compatibility, format, security, or user-visible choice
  needs a decision record and a registry row.
- The automated check proves structural consistency only. Prose matching
  runtime behaviour still depends on source review, tests, and honest evidence.
