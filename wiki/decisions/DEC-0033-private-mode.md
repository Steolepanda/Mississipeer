---
id: DEC-0033
status: accepted
date: 2026-11-21
---

# DEC-0033 — Private mode hides folders behind device-owner authentication

## Context

On 2026-11-21 the owner asked for a way to keep some folders out of sight: not
shown in Folders or Media when the app opens, and on iPhone and iPad not
reachable from the Files app or another app's file browser. Resilio Sync gets the
Files part only when its location is turned off in the Files sidebar. Before this
record every iPhone/iPad folder lived under `Documents/Mississipeer`, which
`UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` expose to Files
(DEC-0025).

## Decision

- **A per-folder, device-local flag.** `ManagedSyncFolderRecord.isPrivate` is
  stored in this device's `configuration.json`. It is never put in a manifest,
  share key, ignore pattern or engine folder setting, so it never reaches peers
  and never changes what syncs. Older records decode as not private. The helper
  keeps the key through its unmodelled-key preservation.
- **Unlock with the device owner, not an app passcode.** `LAPolicy.deviceOwnerAuthentication`:
  Face ID or Touch ID, falling back to the device passcode or Mac login password.
  Nothing secret is stored, and a forgotten app code cannot lock the owner out.
  Making a folder private is refused when the device has no passcode or password,
  because it could never be shown again.
- **Hidden in one place.** `PrivacyFilteredSyncEngine` wraps the sync engine for
  every view model. While locked it removes private folders from each snapshot.
  Media libraries are already shown only when bound to a snapshot folder
  (`MediaLibraryState.registered(in:)`), so their items, search results, playlists
  entries and the queue disappear with them. The player stops when the selected
  item disappears, which clears Now Playing.
- **Lock timing uses events, not a new interval.** iPhone/iPad: a cover goes up when
  the scene leaves `.active` (before the app-switcher snapshot), and private mode
  locks on `.background`. Mac: it locks when the app is hidden, the screen locks
  or sleeps, the Mac sleeps, or the user session switches. It always starts
  locked, and there is a manual lock button. Locking rebuilds Folders and Media,
  which closes any browser or sheet showing a private folder.
  *Amended 2026-12-04:* on iPhone and iPad the whole navigation stack is replaced,
  because the stack itself keeps an opened folder. The cover is a separate window, so it
  also hides sheets, Quick Look and full-screen video, and it stays until the app is in
  front again. The Mac also locks when its last window is closed or minimised. After any
  automatic lock the app opens on the Folders list; the lock button leaves you in the
  section you are in.
- **iPhone/iPad move private folders out of Files.** A private folder lives under
  `Library/Mississipeer Private/`, which Files, Finder device file sharing and
  document pickers never list. Changing privacy moves the folder by `rename` on the
  same volume (atomic; contents, `.stfolder` and the backup flag unchanged):
  1. save `pendingPrivacyMoveURL`;
  2. pause the engine folder;
  3. rename;
  4. save the new `localURL` and flag and clear the pending URL;
  5. point the engine at the new path with the folder's own pause state;
  6. relocate the media library, keeping row IDs, positions and playlists.
  If the rename fails, the pending URL is cleared and the folder resumes. At
  launch, an interrupted move is finished if the directory reached the target, or
  abandoned otherwise. Privacy follows where the directory is. A folder whose path
  is briefly missing has no `.stfolder` marker, which Syncthing reports as an
  error, never as deletions.
- **Disconnecting a private iPhone/iPad folder moves it back** into
  `Documents/Mississipeer`, so its files never become unreachable. Nothing is
  deleted.
- **The Mac does not move or hide files.** Private folders stay where they are and
  remain visible in Finder; the app says so.
- A media scan that finds its root missing when it ends throws its result away, so
  a scan that races a move cannot drop rows or playback positions.

## Consequences

- This hides folders; it does not encrypt them. Anyone with the unlocked device,
  a backup or a Mac's Finder can still reach the files. The interface says so.
- Amends DEC-0025: managed storage is now two roots, the Files-visible
  `Documents/Mississipeer` and the private `Library/Mississipeer Private`.
  `ManagedFolderRoot.contains` accepts both; joins and new shares are still
  created only in the visible root.
- If the owner removes the device passcode, private folders keep syncing but stay
  hidden until a passcode is set again.
- No signed format, rejection path, timing constant or schema version changes.
  `configuration.json` gains two optional keys.
- Not covered: hiding the existence of private mode (the lock button is always
  shown), per-file privacy, and Spotlight/Siri suggestions (Mississipeer donates
  none today).
