---
id: DEC-0047
status: accepted
date: 2026-12-22
---

# DEC-0047 — Members of a shared folder sync with each other without the source

Uses the announcement technique of [DEC-0043](DEC-0043-folder-colors-between-devices.md).

## Context

A device that joined with a share key knew only the source. When the source was off, the
other devices could not sync with each other even if they had every file. The owner wants no
"master" device, and does not want to join or download any existing folder again.

## Decision

- **The source signs a list of the devices it let in**, per share: format version, share ID,
  folder ID, active enrollments' engine device IDs (sorted, at most 64) and the time of issue
  in milliseconds. It is signed with the source's Ed25519 key, which members already have from
  the share's invite. Names and permissions are not in it.
- **It travels as the label of an announcement**: a paused, empty, never accepted engine
  folder `mississipeer-color-members.<folder ID>`, offered only to the members. The ID begins
  with the color prefix so that an earlier version ignores it instead of listing an offer.
  A changed list is removed and added again. A share with one member has none.
- **A member accepts a list only** when the source itself offers it, the signature, share and
  folder match, the member is on it, and it is newer than the saved one (at most 24 hours
  ahead). It then adds the others to the engine and to the folder's device list, and nothing
  else in the folder's configuration changes. The list is saved in the share record.
- **A source that replaced its signing key** signs older shares' lists with the current key. A
  member accepts that key only if it came in another invite it accepted from the same engine
  device and installation. The engine still authenticates the device that offers the list. A
  member with no newer folder from that source must join the old folder again.
- **A missing list changes nothing.** The source may be gone for good; the members keep each
  other. Only a newer signed list removes a member.
- `ShareEnrollmentEngine` does both sides, so it runs in the Mac helper and in the iPhone and
  iPad app, every 5 s, like enrollment.

## Rejected

Syncthing's *introducer*. It covers every folder two devices share, not one share. A device
that is both source and member could get a device it removed added back by another peer.

## Unchanged

- Only the source admits and removes devices, makes keys, and is trusted as the holder that
  makes **Remove Download** safe (DEC-0032).
- Read Only is each device's own folder type, not enforced by the engine. As before, a
  modified app on a read-only device could send changes, and now also to other members.

## Consequences

- Members connect directly, so each learns the others' engine device ID and network address,
  also when a folder is shared with someone else.
- Every device needs this version. Until a device updates, the others show it as offline
  while the source is away, and it may list them as nearby devices.
- The source must be online once to hand out the list, to admit a device, and to remove one.
  A member that has not reached the source since a removal keeps syncing with the removed
  device until it does.
