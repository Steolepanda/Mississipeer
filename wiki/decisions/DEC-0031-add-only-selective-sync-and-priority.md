---
id: DEC-0031
status: accepted
date: 2026-11-19
---

# DEC-0031 — Joined folders start selective; choices only add downloads

> The add-only rule below is superseded by
> [DEC-0032](DEC-0032-online-only-again-and-item-states.md): chosen items can now be
> made online only again. [DEC-0060](DEC-0060-selective-sync-for-any-folder.md) lets any
> folder turn selective sync on, also after Download Everything. The rest stands.

## Context

The owner wants a folder joined by key or QR code to download nothing until files are
chosen, especially on iPhone, with a way to download the whole folder later, a
"Prioritize Download" action on files and folders, and a time estimate from the network
speed. [DEC-0015](DEC-0015-selective-sync-default.md) already decided selective sync is
the default. Its production path was blocked by one measured hazard: re-ignoring a file
this device already downloaded, then un-ignoring it, sends peers a deletion record (the
feasibility evidence). Browsing
ignored files through the global index and choosing a file that was never downloaded
were measured as safe.

## Decision

- **Joins start selective.** A folder joined by key or QR code, on any platform, is
  created with an ignore-all `.stignore` written before the daemon first sees the
  folder, then the same patterns are set over REST. Join destinations are always empty
  (`validateDestination`), so nothing already on the device is ever ignored. Folders
  added from this device's disk are never selective (DEC-0015).
- **Selections only grow.** `ManagedSyncFolderRecord` gains `isSelective` and
  `selectedPaths`. Choosing a file or directory adds it; nothing is ever removed from the
  list. Patterns are `!/<escaped path>` and `!/<escaped path>/**` per choice, then `*`:
  anchored to the folder root, with glob characters escaped, so a choice never matches a
  same-named file elsewhere or a sibling that shares a prefix.
- **Download Everything is one-way.** It clears the patterns and sets
  `isSelective = false`. Turning selective back on would re-ignore downloaded files, the
  unsafe path, so it is not offered until eviction is built under DEC-0015.
- **The coordinator owns the patterns.** On each refresh it compares each selective
  folder's daemon patterns with the saved selection and rewrites them if they differ.
  Folders that are not selective are not touched.
- **Prioritize** calls `/rest/db/prio` for each queued file at or under the path, newest
  call last so the chosen order is kept, because the daemon does not reorder a
  directory's contents. It reads at most 10 need pages of 200 and prioritises at most
  500 files. On an online-only item it first chooses it. A choice that is not queued yet
  is retried once after a scan and a 1 s wait.
- **Time estimates** come from the daemon's per-connection received-byte totals. A
  sample is taken on each refresh at least 0.5 s after the last one; the rate is
  smoothed as `0.5 × previous + 0.5 × new`. The last rate at or above 1 KiB/s is kept
  while idle, so an item that has not started can still be estimated. Below 1 KiB/s no
  estimate is shown. These are display values only; no sync timing changes.
- **The browser shows every item's state** (DEC-0015): on this device, downloading
  (chosen, or in a folder that downloads everything, and not here yet), or online only.
- **Reading daemon replies.** `"ignore": null` (no patterns) and a `null` priority reply
  (nothing queued) are read as empty lists; both appeared against the pinned daemon.

## Consequences

- iPhone and iPad can join a large folder and take only what they need.
- Removing a downloaded copy ("online only again") is still unbuilt; it needs the
  per-file eviction safety work in DEC-0015.
- Folders joined before this change keep downloading everything.
- Pre-existing `.stignore` content in a selective folder is replaced by Mississipeer's
  patterns. A leftover `.stignore` from a failed join no longer blocks choosing that
  destination again.
