---
id: DEC-0007
status: accepted
date: 2026-09-25
---

# DEC-0007 — First-launch migration copies the old database and leaves the original untouched

## Context

Early builds used a sandboxed container location; direct-distribution builds
store data under `~/Library/Application Support/Mississipeer/`. Users who
upgrade must not lose their library, and a failed migration must be recoverable.

## Decision

On first launch, migrate the old sandboxed macOS SQLite database into the
direct-build Application Support location, copying rather than moving and
leaving the original copy untouched. Sync configuration is versioned, written
atomically, and recoverable from a backup; a newer schema is never silently
replaced by an older backup.

## Consequences

- Migration must be idempotent and safe to re-run.
- Historical fixtures that encode old on-disk formats are hash-guarded by
  `docs/verification/fixtures.json`; changing one requires a decision record.
