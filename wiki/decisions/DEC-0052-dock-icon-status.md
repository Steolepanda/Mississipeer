---
id: DEC-0052
status: accepted
date: 2026-12-28
---

# DEC-0052 — The Mac Dock icon can show the sync state and transfer speeds

## Context

The owner asked for the Dock icon to change color with the sync state, and for a graph like the
one in Activity Monitor, both optional. An unplugged SD card must not make it red.

## Decision

- **Settings → Dock Icon**, Mac only: **Normal** (default), **Status color**, **Status and
  activity**. The choice is stored on this Mac in `UserDefaults` (`dockIconMode`).
- **Its own status rules** (`DockIconStatus`), separate from `SyncStatus`, which also counts an
  unplugged drive and two versions of a file as needing attention:
  - **Red**, with an exclamation mark: a folder error, a folder missing from a drive that is
    connected, or an engine that has not run for more than 60 s.
  - **Orange:** downloading, receiving a file list, a scan long enough to report progress, or
    sending more than 100 KiB/s averaged over three samples. The ring fills while downloading.
  - **Gray:** paused, no device online, files waiting for a device, or every folder on a drive
    that is not connected.
  - **Green:** everything else. Two versions of a file, one sleeping device and a folder on an
    absent volume under `/Volumes` do not change it.
- **Drawn, not recolored.** macOS puts the round icon on a plate, and in a small Dock the logo's
  lines are thinner than a pixel. The logo is drawn with thicker lines and a thick ring.
- **`NSDockTile.contentView`**, so alerts and the About window keep the normal icon.
- **Speeds** come from `/rest/system/connections` every **2 s**, compared device by device, and
  only while one of the two options is on. The graph holds 30 samples (one minute), and its top is
  the highest speed in that minute, at least 256 KiB/s.
- The icon reads a privacy filter that is always locked (DEC-0033, DEC-0059). The speeds are totals for all folders,
  as the download speed in Folders already is, so activity in a locked private folder can show as
  movement, never as a name.

## Consequences

- macOS shows the normal icon when the app is not running, also while the background helper syncs.
- The drawn icon does not follow the tinted or clear icon styles of macOS.
- A folder on another drive with the same volume name counts as missing, and is red.
