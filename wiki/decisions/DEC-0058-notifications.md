---
id: DEC-0058
status: accepted
date: 2026-12-28
---

# DEC-0058 — Four kinds of Mac notifications

## Decision

- Two versions of a file, a folder that stops syncing, a device that offers a folder, and a
  finished download of **500 MB** or more. Each has a switch, on by default.
- Shown only while the app is in the background. macOS asks for permission when the first is due.
- A problem must last **60 s**, checked at least every **30 s**. An unplugged drive, a device that
  paused sync, and what was already wrong at launch are not told.
- Conflict counts already told are stored (`notify.knownConflicts`), because counting starts again
  at each launch. The first run only notes what exists.
- **A private folder is never named**, also while private mode is unlocked: a notification stays
  on screen after it is locked.
- An offer does not name the folder, because it may be private on the other device.
- When a folder becomes private or is removed, its delivered notifications are withdrawn.
- A click opens a `mississipeer://` link (`folder`, `folders`, `changes`, `settings`). These links
  only show something.

## Consequences

- No notifications while the app is not running, also when the background helper syncs.
