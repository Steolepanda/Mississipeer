---
id: DEC-0034
status: accepted
date: 2026-11-21
---

# DEC-0034 — Remove All Downloads, keeping only the files that cannot go

## Context

On 2026-11-21 the owner asked for a quick way to free a selective folder's space
without removing files one by one. The iPhone and iPad browsers removed one item at
a time. Under [DEC-0032](DEC-0032-online-only-again-and-item-states.md) one problem
file (open in the player, unsynced, or not yet on the source) refused the whole
request. For a whole folder, that would almost never succeed.

## Decision

- **Remove All Downloads…** on a selective folder that this device receives into:
  - Mac: the folder's ⋯ menu, and the browser's selective bar;
  - iPhone and iPad: the folder's ⓘ details, the long-press menu, and the browser banner.

  Inside a subfolder the browser offers **Remove Downloads Here…**. The action calls
  `makeOnlineOnly` with every chosen path at or under that directory
  (`SyncViewModel.downloadedPaths`). It asks first.
- **Problem files are kept; the rest go.** This amends DEC-0032 steps 2–3:
  - A file whose removal lease cannot be taken, or that fails the version and
    source check, is **kept** and not refused.
  - Kept files are chosen again with deeper rules in the same save that makes the
    paths online only, so they never stop syncing.
  - Only the other files go through ignore, confirmation and removal.
  - If every file must be kept, nothing changes and the first reason is shown, as
    before.
  - If some were kept, the request ends with `keptSome`, which says how many were
    kept and why the first one was.
- Every other DEC-0032 rule is unchanged:
  - only the share source counts as a holder;
  - files are removed only after the engine records them as ignored;
  - a file that changes before removal is kept;
  - pending paths are chosen again after a crash;
  - the 10,000-file limit per request stays.

## Consequences

- No file is removed that DEC-0032 would have kept. The only change is that safe
  files in the same request are no longer held back by unsafe ones.
- A folder with more than 10,000 downloaded files must be cleared one subfolder at a time.
- No format, timing constant or schema changes.
