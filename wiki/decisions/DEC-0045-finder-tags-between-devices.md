---
id: DEC-0045
status: accepted
date: 2026-12-09
---

# DEC-0045 — Finder tags travel from Macs; iPhone and iPad copy them from the engine's record

Follows DEC-0044 (download progress and off-path folder walks), whose browser
draws a file's Finder color tags as dots but could show them only on the device where they
were set. Uses [DEC-0041](DEC-0041-peersynckit-shared-sync-package.md)'s package rule.

## Context

A Finder tag list is the extended attribute `com.apple.metadata:_kMDItemUserTags`, a small
binary property list of strings ("Red\n6"). The pinned Syncthing `v2.1.2` can carry extended
attributes per folder: `sendXattrs` scans them into each file's version, `syncXattrs` writes
received ones to disk, and `xattrFilter` (first matching glob wins; any entry makes unmatched
names denied; size limits per attribute and in total) chooses which. Mississipeer modelled
none of these in `SyncthingFolderConfigurationDTO`, so every whole-record PUT turned them off.

Reading the engine source (`lib/protocol/bep_fileinfo.go`, `lib/fs/basicfs_xattr_unix.go`,
`lib/model/folder.go`, `lib/model/folder_sendrecv.go`, `lib/build/runtimeos.gen.go`) showed:

1. **The iOS build cannot use them.** The iOS engine is built with gomobile for `GOOS=ios`,
   where `build.IsDarwin` is false. `PlatformData.SetXattrs` then keeps nothing from a scan,
   and `PlatformData.Xattrs()` returns nothing from a received version. With `syncXattrs` on,
   the puller passes that empty list to `SetXattr`, which **removes** every local attribute the
   filter permits — the very tag list. Confirmed on the real iOS engine in the Simulator (below).
2. **Receiving ignores the filter.** `SetXattr` writes every name a peer announced; the filter
   only decides which local names are compared and removed.
3. **A device that scans attributes must also apply them.** A scan compares the attributes on
   disk with the device's record, which after a pull is the sender's version. A Mac that scans
   (`sendXattrs`) but does not apply (`syncXattrs` off) finds every file another Mac tagged
   different from its record and announces a version without the tags, then the first Mac
   announces them again.
4. **Only changed files get a new version.** Turning `sendXattrs` on gives a new version to each
   file that has a permitted attribute; a file without one compares equal and keeps its version
   and record. A tag-only version is pulled as a metadata shortcut (no download), reported as
   `ItemFinished` with action `metadata`.
5. **Receive-only folders treat an attribute as a local change** when they scan attributes:
   tagging a file there would offer **Revert Local Changes**.

## Decision

1. **PeerSyncKit models the options.** `SyncthingFolderConfigurationDTO` gains `sendXattrs`,
   `syncXattrs` and `xattrFilter` (`SyncthingXattrFilterDTO`: `entries`, `maxSingleEntrySize`,
   `maxTotalSize`), optional so a record written without them lets the engine use its defaults.
   `SyncthingFileRecordDTO` gains `platform.darwin.xattrs` from `/rest/db/file` (the engine's
   field names `Darwin`, `Xattrs`, `Name`, base64 `Value`).
2. **One filter everywhere:** permit `com.apple.metadata:_kMDItemUserTags`, then `*` denied;
   both size limits 4,096 bytes (`Shared/FinderTagSync`). Every managed folder record except the
   control folder carries it; color announcements (DEC-0043) are untouched.
3. **On a Mac, a folder that can send (Send & Receive, Send Only) scans and applies the tag
   list** (`sendXattrs` and `syncXattrs` on). Applying is required by point 3 above. **Receive
   Only folders do neither**, so a tag set there stays local and never shows as a change.
4. **iPhone and iPad ask the engine for neither.** `FinderTagMirror` copies the tag list from
   the engine's record of the newest version onto the local copy instead:
   - It reads `ItemFinished` (actions `update`, `metadata`; files and folders; no error) on a
     subscription of its own, without waiting, each time the coordinator's event loop wakes.
     The coordinator's own subscription keeps leaving these events out, so a download still
     does not refresh once per file (DEC-0044). A restarted engine is detected from the
     coordinator's events going backwards, and the cursor starts over.
   - For each item, one `/rest/db/file` lookup, on a queue off the coordinator. If the newest
     version came from a device that scans attributes (`Darwin` present), its tag list is set
     on the copy, or removed when that device recorded none. A version from a device that does
     not scan (another iPhone, a Mac on an older version) says nothing about tags: the copy is
     left as it is, including tags set in the Files app.
   - Only the tag attribute is written, only after it parses as a list of strings no larger
     than the filter allows, with `XATTR_NOFOLLOW`, and only for an existing file or folder
     inside the folder with no symbolic link on the way.
5. **The helper writes the same options.** Share enrollment's raw folder PUT
   (`ShareEnrollmentEngine.putFolder`) adds them from the same shared rule, and the recipient's
   pending join folder is created with them, so no PUT turns them off between reconciles.
   `folderConfigurationNeedsUpdate` compares them, so existing folders are rewritten once and
   unchanged ones are not re-PUT.

## Sync safety

- **No deletion is announced and nothing is deleted.** A tag change is a new, non-deleted
  version with unchanged blocks. On iPhone and iPad the mirror writes an attribute the engine
  does not scan there, so nothing is announced; changing an attribute changes neither content
  nor modification time.
- **Selective sync (DEC-0015, DEC-0032) only becomes more careful.** Removing a download
  requires the local version to equal the newest and the share source to hold it. A Mac's tag
  change makes a newer version: until the iPhone has taken it, removal is refused as unsynced;
  if the source has not taken it yet, as not on the source. The eviction fingerprint (size,
  modification time, file number) is unchanged by an attribute. Online-only files are not
  pulled, so nothing is mirrored onto them until they are chosen again.
- **The empty-version record still never wins.** It is written only when a removed file is
  chosen again in a Send & Receive folder; a tag change is a real version from the Mac.
- **Receive-only folders are unchanged:** a Mac scans no attributes there, and an iPhone or iPad
  writes the attribute outside the engine's view.
- **Ignore patterns, pause, holds (DEC-0040), private mode (DEC-0033) and signed payloads
  (DEC-0006) are not involved.** No new interval or timeout is added.

## Consequences

- Tags set in Finder on a Mac show as dots on iPhone and iPad once the file's version arrives,
  and between Macs on the new version. Each tagged file gets one new version when a Mac first
  runs this version (a metadata update for peers, no download).
- **Residual risk, Macs only:** the engine writes every attribute name a paired peer announces,
  whatever the filter. A modified or hostile peer could set attributes such as
  `com.apple.quarantine` or `com.apple.FinderInfo` on a Mac's copies; a scan announces only
  the tag list afterwards, so such names do not spread further. Peers can already write any
  file content (DEC-0010); iPhone and iPad never apply anything but a validated tag list.
- A Mac pulling a version from a device that does not scan attributes — an iPhone's edit, or a
  Mac on an older version — applies "no tags". A content change replaces the file and loses its
  tags anyway, as before; a metadata-only change from such a device now also clears them.
- Tags set on an iPhone or iPad (Files app) stay on that device.
- The mirror misses items finished before its subscription starts (at the first event batch
  after the engine starts) or more than the engine's event buffer between two event batches;
  those copies get their tags at the next version. Each finished item costs one REST lookup on
  iPhone and iPad.
- Not checked: physical devices, real networks, signed builds, and tags on very large folders.

## Verification

- PeerSyncKit `SyncthingRESTClientTests`: the options survive reading a record and writing it
  back, a record without them leaves them out, and file records decode the Mac's attributes.
- `FinderTagSyncTests`: the per-platform options, the filter and the helper's raw fields, the
  reconcile comparison, event parsing, which records change a copy, writing and removing only
  the tag attribute, and path safety.
- Real engines on loopback (`SelectiveSyncthingIntegrationTests`, pinned `v2.1.2`): a Mac and a
  phone-configured peer (tags reach the copy through the mirror; untagged files keep their
  version; a receive-only phone copy shows no local change after a rescan; changed and removed
  tags follow), and two Macs (each applies the other's tags; rescans announce nothing new).
- `Scripts/test-finder-tags-simulator.sh`: the gomobile iOS engine (`os` = `ios`) in the iPhone
  17 Simulator and a private Mac engine. The tag reaches the iPhone copy through the mirror and
  nothing is announced back; with `syncXattrs` on, the iOS engine removed the copied tag
  instead of applying the Mac's new one (point 1).

Evidence: 2026-12-09 Finder tags between devices.
