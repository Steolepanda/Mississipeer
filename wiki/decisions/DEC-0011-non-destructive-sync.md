---
id: DEC-0011
status: accepted
date: 2026-09-25
---

# DEC-0011 — Sync operations are non-destructive to user files

## Context

A managed sync product that can delete or overwrite user media on a mode change,
a pause, a stop, or a conflict is unsafe to hand to a non-expert user.

## Decision

Stopping sync never deletes user files. Removing a Library binding while sync
remains active causes the binding to be restored. Conflict copies are presented
as **Two versions found** and neither version is overwritten or deleted
automatically. New local folders default to Send Only, and enabling Two-Way
always presents a modification/deletion warning.

## Consequences

- Conflict resolution stays a manual user action; the app never auto-merges.
- `SyncFolderMode` changes, shares, and enrollment passes must preserve an
  explicit pause rather than silently resuming a folder.
