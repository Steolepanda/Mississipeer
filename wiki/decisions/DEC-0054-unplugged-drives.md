---
id: DEC-0054
status: accepted
date: 2026-12-28
---

# DEC-0054 — A folder on a drive that is not connected is not a problem

## Context

SD cards and external drives are unplugged all the time. Their folders were counted as needing
attention, which hid the real problems.

## Decision

- A folder is on a **disconnected drive** when it lies under `/Volumes/<name>` and `<name>` is not
  a mounted volume. An empty directory left at that path does not count as the drive.
- Such a folder reads **Drive not connected** in gray, stays out of **Needs Attention**, and is
  counted apart in the status line. `SyncStatusReducer` skips it. A folder missing from a drive
  that is connected is still a problem.
- macOS tells the app when a drive mounts. The folders on it are then checked at once instead of
  at the engine's next look. Nothing is stored and there is no new interval.

## Consequences

- Another drive with the same name counts as connected, so its folders show as missing. The
  engine's folder marker keeps it from syncing the wrong drive.
- macOS only; iOS folders are always inside the app.
