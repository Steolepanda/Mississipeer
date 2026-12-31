---
id: DEC-0032
status: accepted
date: 2026-11-19
---

# DEC-0032 — Downloads can be removed again; every item shows where its download stands

> [DEC-0060](DEC-0060-selective-sync-for-any-folder.md) changes who counts as having the file: the
> source can be selective too, and devices say whether they keep the whole folder.

## Context

[DEC-0031](DEC-0031-add-only-selective-sync-and-priority.md) made selective sync
add-only: nothing chosen could be made online only again, because the
2026-10-02 feasibility evidence
found that choosing a removed file again sends peers a deletion record.
[DEC-0015](DEC-0015-selective-sync-default.md) also asks for a clear state on every
item: on this device, online only, downloading, or waiting for a device.

Reading the pinned Syncthing v2.1.2 source (`lib/model/folder.go`,
`scanSubdirsDeletedAndIgnored`) explains that deletion record. When an ignored file
is un-ignored and is not on disk, the scanner marks it deleted, and because the old
record carried the ignored flag it sets the version to an **empty vector** "so that
it doesn't win against anything". In a Receive Only folder the record also carries
the receive-only flag, which peers treat as invalid. In a Send & Receive folder it
is sent as a plain deletion with an empty version. An empty version is older than
every real version, so it can never replace, delete or conflict with a file on
another device; the receiver then downloads the file again.

A second fact surfaced while testing: `/rest/db/file`'s `availability` lists every
connected device whose record has the current version, **including devices that
keep that file online only** (their ignored record keeps the version). `completion`
and `remoteneed` ignore that flag too. So no REST call tells a real copy from an
online-only one.

## Decision

- **Remove Download** (iPhone, iPad, Mac) makes chosen items online only again in a
  selective folder this device receives into. On an item that has not arrived it
  stops the download (**Stop Download**).
- **Rules.** `ManagedSyncFolderRecord` gains `onlineOnlyPaths` beside
  `selectedPaths`. The deepest rule at or above a path decides; a path no rule
  covers is online only. Patterns are written deepest first (`!/<path>` to
  download, `/<path>` to stay online only, each also with `/**`), then `*`.
  Choosing a directory removes every narrower rule inside it, and so does removing
  it. Redundant rules are dropped.
- **Who counts as having the file.** Only the folder's share source, the device the
  key came from. A folder added from a device's own disk is never selective
  (DEC-0015), so the source keeps full contents. The engine's holder list is used
  only to confirm that the source is connected and holds the current version.
- **Removal order** (`SyncthingCoordinator.makeOnlineOnly`, `SelectiveEviction`):
  1. Refuse a folder that is not selective, is Send Only, or is paused, and refuse
     more than 10,000 local files in one request.
  2. Take a removal lease on every file, so a file open in the player or Quick Look
     blocks the request.
  3. Check every local file. The engine must hold a live, scanned, non-ignored
     record for it whose version equals the global version (compared as a set).
     The record's size must match the file on disk, and its modification time must
     match within 1 s. The source must be connected and listed as holding that
     version. Any failure refuses the whole request with nothing changed.
     (Amended by [DEC-0034](DEC-0034-remove-all-downloads.md): failing files are
     kept and chosen again; the rest proceed. Nothing changes only when every file
     fails.)
  4. Save the new rules and add the paths to `pendingOnlineOnlyPaths`, then set the
     patterns.
  5. Scan the paths. Wait until the engine records every file as ignored and not
     deleted, which peers see as "not here", polling every 0.5 s for at most 30 s.
     On timeout or error, choose the paths again and stop; nothing is removed.
  6. Mark the files online only in Media (below). Remove each file whose size,
     modification time and file number still match what was checked, then remove
     directories under the paths that are now empty. A file that changed is kept,
     chosen again, and reported.
  7. Clear the pending paths.
- **Crash recovery.** On refresh, any path left in `pendingOnlineOnlyPaths` (the
  app quit mid-removal) is chosen again before patterns are reconciled. A file
  still here therefore never stays ignored, which would stop it syncing. One
  already removed downloads again.
- **DEC-0015's "never announced as a delete" is clarified, not weakened, for
  choosing again.** Choosing a removed file again in a Send & Receive folder sends
  the engine's empty-version deletion record described above. It is allowed
  because it can never win against a real version and never removes a file on any
  device; the pinned-daemon test checks that the source keeps its bytes and
  version and is never marked deleted. Removing a download never sends a deletion
  record in any mode: the engine records the file as ignored before the file goes.
  Receive Only folders send no deletion record at all.
- **Media keeps the row.** Before removal the coordinator tells the indexer the
  paths are online only. The scanner keeps an existing row that is not on this
  device instead of dropping it, so its ID and playback position survive (deleting
  the row would cascade-delete its playback state). A file that returns under the
  same path, size and modification time is matched to the same row.
- **Per-item states.** The browsers show five states: on this device, **Downloading**
  (bytes arriving now), **Waiting to download** (queued, and a connected device has
  it), **Waiting for a device** (no connected device has it), and **Online only**.
  `remoteEntries` reads at most 5 need pages of 200 and asks for holders of at most
  40 queued files per listing; beyond that the folder's connected peers decide.
  These are display values; no sync timing changes.

## Consequences

- A phone or laptop can free space without touching any other device.
- Removing needs the folder's source connected. A file whose only full copy is on
  another recipient cannot be removed, by design.
- Folders that download everything (added from this device, joined before
  2026-11-19, or after **Download Everything**) have no Remove Download; turning
  selective sync back on for them is still not offered.
- An online-only Media row whose file is later deleted on every other device stays
  listed as not on this device until the folder is removed. Playing an online-only
  item still needs it downloaded first; the Library cannot fetch it yet.
- If a later Syncthing changes the empty-version rule or starts excluding
  online-only devices from `availability`, the pinned-daemon test fails and this
  decision must be reviewed.
