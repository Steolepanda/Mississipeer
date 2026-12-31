---
id: DEC-0060
status: accepted
date: 2026-12-31
---

# DEC-0060 — Selective sync can be turned on for any folder

Amends [DEC-0015](DEC-0015-selective-sync-default.md),
[DEC-0031](DEC-0031-add-only-selective-sync-and-priority.md) and
[DEC-0032](DEC-0032-online-only-again-and-item-states.md).

## Context

Only a folder joined by key could be selective, and **Download Everything** could not be undone.
On 2026-12-31 the owner asked that any folder can switch, also one added on this device.

DEC-0032 removes a file only while the share's source has it, because the source always kept
everything. The engine's holder list cannot replace that rule: it also names devices that made the
file online only. With a selective source, two devices could each count on the other's copy and
remove the last one.

## Decision

- **Turning it on changes nothing that syncs.** `selectedPaths` becomes `["/"]`, which means
  everything downloads unless an online-only rule says otherwise. The patterns then have no final
  `*`, so files added later, here or elsewhere, keep syncing. **Remove All Downloads** makes the
  top-level items online only and keeps this rule.
- **A Send Only folder becomes Two-Way**, because the engine never downloads into a Send Only
  folder. The confirmation says so. Send Only cannot be chosen while the folder is selective.
- **A project folder, or one with its own `.stignore` rules, is refused** with the reason:
  selective sync owns the ignore rules and would replace them. The owner turns those off first.
- **Devices say whether they have a full copy** (`FolderCopyAnnouncement`), as paused, empty engine
  folders in the way of [DEC-0043](DEC-0043-folder-colors-between-devices.md):
  - `mississipeer-color-partial-copy.<folder>-<device>`: this device is selective, or has not
    finished Download Everything. Sent when there is no full source to count on.
  - `mississipeer-color-full-copy.<folder>-<device>`: the answer to it, from a device that
    downloads everything, has no project or ignore rules, and is not still restoring.
- **Who counts as having a file:** a device of the folder that announces a full copy, and the
  share's source unless it announces a partial one. All other DEC-0032 checks stay, per file.
- **A device first withdraws its own promise, then waits 30 s, before it may remove anything.** A
  connected device hears the withdrawal within seconds, so two devices that switch at the same time
  each see that the other no longer counts.
- **After Download Everything a device counts as full only after a finished scan with nothing left
  to download**, because until then the engine still lists the old online-only records as copies.

## Consequences

- At least one full copy stays. If every device is selective, no file can be removed.
- Files in a folder added here can be removed only while another device with the whole folder is
  connected and runs this version or later. An earlier version never answers, so it never counts.
- An earlier version ignores the announcements. It cannot turn selective sync on, and no device
  counts on its copy, so it cannot remove a last copy either.
- Going back to an earlier app version is not supported for a folder switched this way: it does not
  know the `"/"` rule and would ignore the whole folder. Files stay on disk but stop syncing.
- In a very large folder a scan can take longer than the 30 s request limit. The device then keeps
  saying "partial", which is safe, and tries again.
- As before, a file put into an online-only directory on this device does not sync until that
  directory is chosen again.
