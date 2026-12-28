---
id: DEC-0057
status: accepted
date: 2026-12-28
---

# DEC-0057 — A list of recent changes, kept on this Mac

## Decision

- The engine's `LocalChangeDetected` and `RemoteChangeDetected` events are read with their own
  long poll (60 s timeout, the existing backoff), apart from the main event loop.
- An entry holds the folder, path, kind, device name and time. Folders and internal control
  folders are left out. The newest **500** are kept in `Sync/recent-changes.json` (`0600`),
  written at most every **10 s**.
- The open list and the menu bar panel read it every **2 s**. Four or more alike changes in a row
  become one row.
- An entry shows only while its folder is in the privacy-filtered snapshot, so a locked private
  folder or a removed one shows nothing.

## Consequences

- The file on disk contains paths, also of private folders. Private mode hides and does not
  encrypt (DEC-0033). Diagnostics never include this file.
- Changes made while the app is closed are missing, also when the background helper syncs.
- macOS only.
