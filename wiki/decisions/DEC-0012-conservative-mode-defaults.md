---
id: DEC-0012
status: accepted
date: 2026-09-25
---

# DEC-0012 — Sync-folder mode defaults are conservative

## Context

Send Only, Receive Only, and Two-Way have very different data-loss properties. A
default that can propagate deletions surprises users.

## Decision

New local folders are Send Only. Offered folders require an explicit destination
and begin Receive Only. Two-Way is an explicit advanced change that always
presents a modification/deletion warning.

## Consequences

- The Sync and Devices views must show the mode on every row so a user can see
  what a folder can do.
- Tests must cover that a mode change, share, or enrollment pass cannot silently
  undo a pause — a defect fixed on 2026-09-23 (see
  `../evidence/2026-09-23-sync-engine-review.md`).
