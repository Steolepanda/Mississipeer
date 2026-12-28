---
id: DEC-0053
status: accepted
date: 2026-12-28
---

# DEC-0053 — The media index is read once, and a scan writes only what changed

## Context

Every scan of one library ended by reading the whole database again. With 69 folders and 147,535
rows, the start-up scan read all rows about once per library, and wrote every row back unchanged.
The app used 200–370 % CPU for 3 min 40 s after launch, and again after file changes. Folders and
the first sync refresh both waited for the first of these reads, so Folders said "Sync off" and
"Add your first folder" meanwhile.

## Decision

- **The indexer owns the index in memory.** It is the only writer of libraries and media rows. It
  reads the libraries once, and a library's rows once, when its folder is registered. Another
  read happens only if a save fails, because memory and database may then differ.
- **A scan saves the difference.** `updateMediaIndex(for:changed:removed:)` writes the changed
  rows, removes the missing ones and updates the library, in one transaction. A saved row keeps
  its stored position and last-played time, as before.
- **Positions are read apart.** The player writes them behind the indexer, so each refresh and
  scan reads the few rows with saved playback (`loadPlayedItems()`), not the index.
- **Folders does not wait.** `SyncViewModel.load()` takes the sync snapshot first. The
  coordinator's refresh skips library bindings until the index is loaded
  (`MediaLibraryIndexing.hasStarted()`), then refreshes once more to settle them.
- **Less repeated work per update.** State streams keep only the newest state. The scanner asks
  once per file type whether a file is media. The preview cache makes keys only for folders with
  previews on. The player recalculates only when items or registered folders changed.

## Consequences

- A library whose folder is on an unplugged drive is not written at all, so its rows stay.
- Another writer of `libraries` or `media_items` would not be seen until the next launch. New code
  must go through the indexer.
- `MediaMetadataExtracting.supports` must depend on the type and extension alone.
- The database format is unchanged.
