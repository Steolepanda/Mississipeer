---
id: DEC-0025
status: accepted
date: 2026-10-15
---

# DEC-0025 — iPhone/iPad join shared folders by key into managed storage

## Context

The production iOS app ran the embedded engine (DEC-0014, DEC-0020) but could
not acquire a folder: every add/join path threw `macOnly`. The owner needs a
daily-driver alpha on iPhone and iPad today (2026-10-15). A share key already
carries everything a recipient needs: the source Mac verifies the signed join
proof and admits the device. Pairing is not required to receive one folder.
Selective sync (DEC-0015) is not built. The owner approved interim whole-folder
sync on iOS on 2026-10-07 (daily-driver plan, D1). This record supersedes that
plan's WP3.1 placeholder number (DEC-0022 was used for the app shell).

## Decision

- On iOS, `joinShare` is allowed only into a directory strictly inside
  `Documents/Mississipeer/` (`ManagedFolderRoot`). Any other destination is
  refused with `unmanagedDestination`. The user never chooses a path.
- Each join creates a new, empty directory named from a sanitized folder name
  (no separators, control characters or leading dots; numeric suffix on
  collision). Existing directories are never reused, so a join can never merge
  into unrelated files. Stored paths are rebased on load (DEC-0021).
- The managed root is visible in the Files app (`UIFileSharingEnabled`,
  `LSSupportsOpeningDocumentsInPlace`) and **excluded from iCloud Backup**:
  these are copies of folders that live on the owner's Macs, and backing up
  media would fill iCloud storage. The private engine home stays as DEC-0020.
- Interim mode: every iOS join is **Keep everything**. The whole folder
  downloads, and the UI says so. Read Only maps to Receive Only and Read & Write
  to Send & Receive, exactly as on Mac. This amends DEC-0015's default until
  selective sync ships; retire this point when it does.
- Joining turns on sync (`backgroundSyncEnabled`, which on iOS means "sync while
  the app is open"). If the engine is not yet running, the join is queued with
  its managed destination and resumes when the engine starts.
- iOS still does not create shares, add a folder from the device, accept
  pending offers from paired devices, or pair. Those controls are not shown.
  (DEC-0029 later added sharing from the device and moved the backup flag from
  the root to each folder; joined folders remain excluded.)
  The Folders screen states that sync runs only while Mississipeer is open.

## Consequences

- Disconnecting removes the folder from sync and keeps its files on the
  device; nothing is deleted on other devices.
- A file deleted in the Files app inside a Read & Write folder is a real
  deletion and propagates, as it would on a Mac. Read Only folders keep local
  changes local (Receive Only).
- The phone receives a share only while the source Mac is online and its share
  accepts new recipients; the phone is not a share source (deferred WP2.3).
- Signed formats, rejection paths and timing constants are unchanged.
