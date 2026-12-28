---
id: DEC-0059
status: accepted
date: 2026-12-28
---

# DEC-0059 — A menu bar icon with a small panel

## Decision

- Mac only, on by default, with a switch in Settings → Menu Bar. macOS 13's `MenuBarExtra`.
- The icon and first line use the Dock icon's status rules (DEC-0052), so both always agree.
- The panel shows the state, speeds, Pause All, the last five changes, Open, Settings and Quit.
- Speeds are read every 2 s only while the panel is open or the Dock icon shows them.
- **Private folders never appear in it**, also while private mode is unlocked: the menu bar is seen
  apart from the window, for example on a shared screen. The panel, the Dock icon and notifications
  read a second privacy filter that is always locked (`AppContainer.alwaysLockedSyncEngine`).
  Pause All in the panel leaves private folders out too.
- Speeds are totals for all folders, so activity in a private folder can show as movement, never
  as a name (DEC-0052).

## Consequences

- The icon goes away when the app quits, also while the background helper syncs.
