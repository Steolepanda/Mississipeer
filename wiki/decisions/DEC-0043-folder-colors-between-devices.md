---
id: DEC-0043
status: accepted
date: 2026-12-04
---

# DEC-0043 — Folder colors travel between devices in an announcement label

Amends [DEC-0042](DEC-0042-folder-color-groups.md), which kept color groups on each device.

## Context

The owner does not want to choose the same colors again on every device. The Mac, iPhone
and iPad know each other only through share keys: there is no pairing and no control
folder between them, iPhone and iPad publish no signed manifest, and most shares are
read-only, so a file inside the folder could not travel back to the source.

## Decision

- **Each device announces the color of each shared folder to the devices that have it.**
  An announcement is an engine folder `mississipeer-color-<folder ID>-<first 7 characters
  of the sender's device ID>`: always paused, without files, never accepted. Its label is
  `mississipeer-color:` and base64 JSON: format version, folder ID, when the color was
  chosen, and the group's identifier, name, color and own change time. Peers read it from
  the engine's list of offered folders. The engine authenticates the sender and keeps the
  offer while the app is closed. It has no files, so no directory is created and no share
  permission is loosened.
- **The newest choice wins**, per folder and separately per group's name and color. Times
  are milliseconds since 1970. A local change is always dated later than what it
  replaces, so a slow clock cannot make it lose. No Group travels too.
- **An announcement is accepted only from a device the folder is shared with**, and only if
  it is well formed: at most 2,048 bytes, a name of at most 100 characters without control
  characters, six hex digits, and a time no more than 24 hours ahead. A device keeps at
  most 100 groups from announcements.
- **A changed announcement is removed and added again**, because the engine does not tell
  peers when only a label changes. One call at a time does this, from the saved state.
- **Nothing is announced until a color is chosen.** Announcements are never shown as folder
  offers.

## Not shared

The order of the groups, groups no shared folder uses, headings, filters, and the Private
flag. Removing a group on one device takes its folders out of it everywhere, but the empty
group stays in the other devices' lists.

## Consequences

- Everyone a folder is shared with sees its group's name and color, and can change them,
  also with a read-only key. The app does not know which devices belong to the owner.
- The default groups have the same identifiers everywhere, so renaming **Red** renames it
  on each device that has a folder in Red.
- Colors pass through the device that shares the folder, and only while two devices are
  connected.
- An app version from before this decision lists an announcement as an offered folder.
  Update every device.
