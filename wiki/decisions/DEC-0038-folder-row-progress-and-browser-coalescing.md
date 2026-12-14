---
id: DEC-0038
status: accepted
date: 2026-11-23
---

# DEC-0038 — Folder rows show engine progress; browsers coalesce reloads

## Context

On 2026-11-23 the owner reported three things:

- browsing large folders on iPhone was slow and jumpy;
- a subfolder sometimes showed the shared folder's root items, "as if the index
  didn't finish";
- they could not tell what a folder was doing. They asked for a progress bar for
  indexing, for the file list syncing between devices, and for downloads, drawn as
  the folder's row.

What the pinned Syncthing v2.1.2 reports:

- `/rest/db/status` gives `state` (`scanning`, `scan-waiting`, `sync-preparing`,
  `syncing`, `sync-waiting`, `idle`, …), `globalFiles`/`globalDirectories`, and
  `needBytes`. `inSyncBytes` is `globalBytes − needBytes`, so files a selective folder
  ignores count as in sync. In a selective folder the overall percentage therefore sits
  near 100% even while a chosen file downloads.
- `FolderScanProgress` events carry `current`/`total` bytes of the running scan. They
  are sent every 2 s by default, and Mississipeer leaves `scanProgressIntervalS` unset.
- `RemoteIndexUpdated` events report each index batch received from a peer. The
  peer's announced `MaxSequence` stays inside the engine; no REST endpoint exposes it.
  So **there is no total for the incoming file list.**

Two browser problems compounded the lag. Each view re-listed its directory, asked the
engine for remote items (up to 5 need pages and 40 per-file lookups) and re-walked
every subfolder for its totals whenever `progress` or `needBytes` changed, which is
many times a second during a sync. Each redraw also merged and sorted the whole
listing again.

The "root items in a subfolder" defect had a separate cause: a path comparison. On a
device the container is `/private/var/…`, and Foundation drops `/private` only from
paths that exist. A subfolder still only on other devices kept `/private` while the
root lost it, so its relative path came out empty, which means the root. Downloading a
file inside it then failed path validation, and the user saw "The operation could not
finish. Check background sync and try again."

## Decision

1. **Each folder carries a `SyncFolderActivity`**, worked out by
   `SyncFolderActivityTracker` in the coordinator:
   - `indexing(fraction:)` while the state is `scanning`/`scan-waiting`. The fraction
     comes from `FolderScanProgress`, once reported.
   - `receivingFileList(items:)` while the global item count grows, or while index
     batches keep arriving right after it grew. A single edit from a peer (one batch,
     no growth) does not count. **It shows the count listed so far, never a
     percentage**, because the engine knows no total.
   - `downloading(fraction:)` while bytes are needed and the state is `syncing`,
     `sync-preparing` or `sync-waiting`. It is measured against the most bytes needed
     since the folder was last fully downloaded, so each run climbs from 0%, also for
     one chosen file in a huge selective folder.
   - `idle` otherwise, while paused, or while waiting for a device (the engine stays
     `idle` when it cannot pull).
2. **The row is the progress bar** (`FolderActivityFill`, Mac and iPhone/iPad). A tint
   grows across the row with a thin line along its bottom for a known fraction. A band
   sweeps across the row for the file list, which has no total. With Reduce Motion the
   band becomes a steady tint. The status text names the phase.
3. **The event loop subscribes to `FolderScanProgress` and `RemoteIndexUpdated`.** A
   batch with only those events does not trigger the full status refresh: scan progress
   is applied to the published snapshot in place, and a finished index batch is
   followed by the engine's own `FolderSummary`, which refreshes.
4. **Browsers coalesce reloads** with `FolderBrowserListing.refreshCoalescing` (1 s,
   the same as the library file monitor's FSEvents debounce). Opening a folder lists it
   at once. While the same folder syncs, every change restarts the wait, so a burst
   costs one reload. The refresh key uses whole percents, not bytes. Local items show
   before the engine's remote listing returns. Subfolder totals are walked only for
   subfolders not counted yet, or when the listing changed or on pull to refresh. The
   arranged rows are kept in state. Choosing or removing a download re-arranges at once,
   without waiting for a reload.
5. **Paths are compared through `FolderBrowserListing.comparablePath`**, which drops a
   leading `/private` from `/private/var/` and `/private/tmp/` after resolving. Relative
   paths also require a component boundary, so `Music` no longer matches `Musical`.

## Consequences

- The incoming file list has no percentage. A real one needs the peer's sequence: a
  change to the pinned engine, or a figure the source publishes in its manifest. Both
  are compatibility surfaces (DEC-0003, DEC-0006) and are not done here.
- Uploads from a Send Only folder show no fill. The local engine needs nothing for
  them, and per-peer completion is not yet read for rows.
- A browser can show items up to about 1 s behind the engine while a folder syncs.
  Pull to refresh is still immediate.
- The sweep animation runs only while a folder is receiving its file list, and not at
  all with Reduce Motion.
- Tests: `SyncFolderActivityTests` covers the phases and the single-edit case;
  `FolderBrowserSortTests` reproduces the `/private` defect with `/private/tmp`.
