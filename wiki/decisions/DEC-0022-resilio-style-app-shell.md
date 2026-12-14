---
id: DEC-0022
status: accepted
date: 2026-10-07
---

# DEC-0022 — Resilio-style app shell and Pause All

## Context

V1 replaces Resilio Sync for the owner (DEC-0013), so the app should be as easy
to read at a glance as Resilio's main window. Before this change the shell was
Sync (a Folders | Library segmented control), Player, and Preferences. Media
browsing sat under Sync, apart from playback. Adding things used a small menu,
and the folder list carried a large header, a Direction column, and card panels.
The owner asked for a design inspired by Resilio, with the media player in its
own section. They chose these options:

- keep the macOS sidebar, with a large + at the top;
- three sections: Folders, Media, Settings, with trusted devices staying inside
  Settings as in Resilio;
- a global Pause All plus per-folder pause, so they can pause everything and
  then resume one folder to sync it alone;
- Mac first; iPhone/iPad keep their current layouts under the new section
  names.

## Decision

- `AppSection` is exactly **Folders**, **Media**, **Settings**. The Mac sidebar
  puts a large accent **+** above them. It opens a panel with **Add a Folder**,
  **Enter a Key or Link**, and **Pair a Device**, each with a one-line
  explanation. Command-O still adds a folder.
- **Media** holds a **Library | Now Playing** segmented control. Playing an
  item opens Now Playing. The mini-player shows everywhere except Now Playing.
- **Folders** is one flat Resilio-style table: text filter tabs (All, Syncing,
  Needs Attention, Paused, On Other Devices), toolbar search, and Name, Status,
  and Peers online columns. Hovering or selecting a row shows Pause/Resume,
  Share, and a ⋯ menu; the same actions are on right-click. Mode changes and
  sharing to devices stay in the ⋯ menu, so the safety confirmations are
  unchanged.
- **Pause All** is a set of ordinary per-folder pauses, sent one at a time
  through the existing `setFolderPaused` path. It is **not** a new global
  daemon switch or a persisted global flag. Resuming a single folder afterwards
  therefore syncs only that folder, and the stored per-folder pause flags stay
  the single source of truth. Remote-only and unregistered rows are skipped.
  Partial failure leaves the folders that succeeded as they are and reports
  "N of M folders could not be paused".
- The Folders status bar shows a summary computed from the snapshot. It does
  not show a "last synced" time: the coordinator has no trustworthy per-folder
  last-sync timestamp (`lastUpdatedAt` is the snapshot build time for local
  folders), and the UI must not show invented data.

## Consequences

- No engine, helper, configuration-format, timing, or signed-payload change.
- A History/Activity tab and a real "last synced" time would need new
  coordinator data from Syncthing's folder statistics or events. They are
  deferred.
- iPhone/iPad use the same three sections and the Media tab, but without the
  + panel: iOS still has no folder ingestion or pairing, so it shows no control
  that cannot work.
- Pause All sends N configuration writes for N folders, each under the usual
  `flock`. That is acceptable at personal-library scale. A batched controller
  API would need its own decision if it ever touches the helper protocol.
