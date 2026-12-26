---
id: DEC-0051
status: accepted
date: 2026-12-26
---

# DEC-0051 — Export a color group to one file, and import it on another device

Builds on [DEC-0048](DEC-0048-several-folders-at-once.md) (several folders at once) and
[DEC-0043](DEC-0043-folder-colors-between-devices.md) (color announcements).

## Context

The owner has about 30 project folders in one color group. Copying a key for each of them to
another device takes too long. Pairing and Accept All needs both Macs online together, and an
iPhone or iPad cannot pair.

## Decision

- **One file, `.mississipeer`** (type `com.steolepanda.mississipeer.folders`), holds one ordinary
  share key per folder, its color announcement, and whether it is a project. It is JSON with
  `format`, `version` 1, and `content` or `locked`. **The signed key format is unchanged**, so
  the source admits the device with the same checks as for a single key.
- **It is as powerful as the keys in it.** The export sheet says so. A password is optional:
  PBKDF2-HMAC-SHA256 with 600,000 rounds, then AES-GCM. A file may ask for 100,000 to 5,000,000
  rounds, at most 4 MB and 1,000 folders. A newer version is refused.
- **Exporting makes missing shares and changes nothing else about a folder**, except that
  Read & Write (the default) turns Send Only folders Two-Way, as Enable Read & Write does.
  Keys with less than 7 days left are replaced together, as Rotate Keys does; devices that
  joined stay. Otherwise the same keys are used again, so an earlier file keeps working.
- **Left out, by name and with the reason:** folders joined from another device, folders with
  Allow New Devices off, and Receive Only folders without a share.
- **Importing asks for one place.** On a Mac each folder goes into that directory, by the rules
  of Accept All: a directory with the same name is used, otherwise a new one is made. The
  default is to download everything. iPhone and iPad use Mississipeer's own storage, and the
  default is to choose what downloads. Folders already synced here are not offered.
- **Each folder joins on its own.** One that fails is reported and leaves nothing behind.
- **Private is never exported.** The list comes from the privacy-filtered snapshot, so a hidden
  folder is not in it while private mode is locked.
- Export and import wait up to 30 s for the engine (every 0.5 s), because opening a file can
  start the app.

## Rejected

- **One new key for a whole group.** It would be a new signed format, and older versions could
  not admit it.
- **Exporting the device's settings or identity.** Two devices must never share an identity.

## Consequences

- Anyone with an unprotected file can join its folders until Allow New Devices is off or the
  keys are rotated. The keys last 30 days at most.
- The device that exported must be on, with sync running, when the other one joins.
- Folders added to the group later are not in an earlier file. Export again; folders already
  synced are skipped.
