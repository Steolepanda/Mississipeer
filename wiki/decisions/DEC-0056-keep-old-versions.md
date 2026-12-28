---
id: DEC-0056
status: accepted
date: 2026-12-28
---

# DEC-0056 — A Mac keeps files that another device replaced or deleted

## Context

A deletion on one device removes the file everywhere. The owner wants to be able to undo that.

## Decision

- The engine's own **trash can** versioning is used: a file that another device replaces or
  deletes is moved to the folder's hidden `.stversions`. That folder is never synced.
- **Mac only, on by default, 30 days.** Settings → Old Versions offers 7, 30, 90 days, 1 year or off.
  The choice is stored on this Mac (`keepOldVersionsDays`).
- It is set in the engine's **folder defaults** first and then in each folder that differs, once
  per engine start and per change. Two real engines (v2.1.2) showed that a later replacement of a
  folder's settings without this key takes the default, so PeerSyncKit needs no change.
- Turning it off stops only the trash can type and leaves kept files where they are.
- **Old Versions…** lists the kept files, newest first, and restores one. A restore never
  overwrites: if the file exists again, the old one comes back as "(old version)".

## Consequences

- Kept files use space on the same drive.
- A file deleted or changed **on this Mac** is not kept here; that is what the Trash is for. The
  other devices keep it if they are Macs with this setting.
- One version per path: a second replacement within the period replaces the kept one.
- iPhone and iPad keep none, because space is short there.
