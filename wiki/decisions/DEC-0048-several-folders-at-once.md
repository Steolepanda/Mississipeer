---
id: DEC-0048
status: accepted
date: 2026-12-25
---

# DEC-0048 — Add and accept several folders at once, and start from a copy that is already there

Amends [DEC-0040](DEC-0040-project-folders-and-agent-holds.md) (skip rules, accepted folders)
and [DEC-0042](DEC-0042-folder-color-groups.md) (default colors).

## Context

The owner wants to move about 56 projects from Resilio Sync. A hold always covers a whole
folder, so each project must be its own synced folder. Adding them one by one, on two Macs,
is too much work, and the second Mac already has every file.

## Decision

- **Several folders can be dropped or chosen.** A sheet lists them, with one color group (new
  or existing), one direction (Send Only by default) and the paired devices to offer them to.
  A folder that only holds two or more projects is opened into them; it can also be kept as
  one. One ordinary folder is still added at once, without the sheet.
- **Each folder is added on its own.** One that fails is reported by name and does not stop
  the others.
- **Accept All** takes one parent directory. An offered folder uses the directory there with
  its exact name if there is one, otherwise a new one. It never leaves that parent, never
  follows a link, and two offers never share a directory. Receive Only is the default.
- **A share key can also be joined into a directory with files**, on the Mac, after the owner
  confirms. It then syncs whole, because a folder that starts with files cannot start
  selective. It is not queued while the engine is off: a queued join does not record the
  answer, and an older version could not read a new kind of queued operation.
- **Accepted and joined projects get the skip rules too**, on disk before the engine sees the
  folder. Without them this Mac would offer its own `.git` and build output back.
- **More skip rules**: other tool caches, `.DS_Store`, `.venv*`, and Resilio Sync's own
  `.sync` and `*.!sync`. `.swiftpm`, `.wrangler`, `build` and `dist` can hold things that
  cannot be made again, so they remain a choice. Suggestions read nested `.gitignore` files,
  show sizes, and warn about Git repositories, app archives and recordings. The sheet's
  **Skip build output** takes only suggestions with a usual output name and no warning.
- **Sixteen default colors** instead of seven. The position makes the group's fixed ID, so
  new colors are only ever appended. `folderGroupPalette` records which set a file was given:
  saved groups get the new colors once, a removed color stays removed, and an empty list
  stays empty.
- **A new group gets a color of its own**: the one that differs most from every color in use,
  because the default colors are all groups from the start.
- **Media comes after registration.** Every load reads the whole media index, so a batch adds
  its libraries together at its end, scans their files in the background, and keeps the sync
  refresh from adding them one by one. A refresh reads the index only when the folders changed.
- **One form for a folder's URL.** `SyncPathValidator.canonical` always ends in a slash.
  Before, a URL made before the directory existed did not equal the same path read back.

## Rejected

- **Syncing the parent as one folder.** One working agent would stop every project.
- **Deleting the second Mac's copy first.** It downloads everything again for nothing.

## Consequences

- Where both sides differ, the engine keeps one version and saves the other as a
  `sync-conflict` file, also on a Receive Only Mac. Two copies should match before they are
  joined.
- In a Two-Way folder, files that only the second Mac has are sent to the others.
