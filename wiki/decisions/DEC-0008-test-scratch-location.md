---
id: DEC-0008
status: accepted
date: 2026-09-25
---

# DEC-0008 — Test scratch lives under the repository, not the system temporary directory

## Context

Five file-backed tests failed in a restricted environment because the shared
system temporary directory refused read-back or truncation. Running the same
tests at the baseline commit failed identically, proving the cause was the
environment rather than the code under test.

## Decision

Tests create their scratch directories under the repository's gitignored
`.build/test-scratch/`. `MISSISSIPPEER_TEST_SCRATCH_ROOT` overrides the
location for CI or sandboxed runs.

## Consequences

- Tests must not assume the system temporary directory is usable.
- `.build/` is never committed; a clean checkout needs no scratch setup.
