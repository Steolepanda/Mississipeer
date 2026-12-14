---
id: DEC-0044
status: accepted
date: 2026-12-09
---

# DEC-0044 — Per-file download progress, no folder walks on the refresh path, and fixes from the owner's 2026-12-09 list

## Context

On 2026-12-09 the owner reported, among smaller items:

1. the filter-chip bar could be dragged up and down, not only sideways;
2. no **Date Created** sort;
3. **Full Screen** under a video went back to the folder list instead of turning the
   video sideways; the player's own full-screen button should also turn it sideways
   with the portrait lock on;
4. the tab bar had no background, so rows showed through it;
5. the app was so slow while a file downloaded that they waited for it to finish;
6. they want Finder color tags next to files;
7. a swiped download should show its progress in its row;
8. while files download, a row at the top of Folders with the count, time left and
   size, opening every download's bar;
9. the Mac app seemed stuck.

What the code was doing:

- **The Mac app never got past starting.** Both the app's refresh and the helper's
  manifest publisher counted `.sync-conflict-` files by walking every file of every
  folder, in line, each time. One folder is a large tree on a 1 TB exFAT USB drive;
  `sample` showed the walk blocked in `getattrlist` for the whole run (over 25 minutes).
  The helper's supervision loop runs that publisher, so its heartbeat stopped and the
  app showed every folder as **Starting…**. The app's own first refresh was stuck in the
  same walk.
- **On iPhone each refresh walked the folder too**, several times a second during a
  sync, competing with the download's writes and keeping the coordinator busy.
- **The iPhone/iPad browser touched the disk on the main thread on every redraw.**
  `FolderBrowserListing.relativePath(of:root:)` resolves symbolic links (`realpath`, one
  `lstat` per path component) and was called four or five times per visible row per
  redraw (context menu, swipe actions, path menu), and redraws come with every sync
  snapshot. During a download each lookup can wait behind the engine's writes.
- **Folders re-read `configuration.json` on every snapshot** (`listShares`) and assigned
  the result unconditionally, redrawing the whole list each time; `unifiedRows` resolved
  library paths on disk on every redraw too.
- **A large iPhone reports a regular width in landscape.** `RootView` switched from tabs
  to the iPad sidebar layout on a regular width, which rebuilt the screen: turning the
  phone sideways for Full Screen threw away the folder browser and the player sheet. The
  owner's iPhone XS Max is such a phone; its crash log also showed a `UINavigationBar`
  layout exception from the same swap.
- The tab bar's background depends on seeing the scroll view behind it; the mini-player
  `safeAreaInset` inside each tab hid it.
- The chip bar's vertical padding sat inside its horizontal `ScrollView`, so the content
  could come out a fraction taller than the bar and scroll vertically.

## Decision

1. **Conflict counts are cached and counted in the background** (`Shared/SyncFolderConflictCounts`,
   used by the app's refresh and the helper's manifest publisher). A caller reads the last
   count (0 until the first finishes). A folder is counted again at most every
   **600 s** (`recountInterval`), in a detached utility task, visiting at most **50,000**
   items (`entryLimit`) and still stopping at 100 conflicts. **Check for Changes** asks for
   a new count. The cap means a folder with more items than that may under-count its
   conflicts; refresh and the helper heartbeat never wait on a disk walk.
2. **The browser builds paths from names.** Each `IOSFolderBrowserView` is given its
   folder-relative directory; an item's path is that plus its name, and the title's path
   menu splits it. No path is resolved on disk while drawing. Library matching in Folders
   compares IDs first and caches resolved paths. Shares are re-read only when the set of
   folders or pending share operations changes, and assigned only when they differ.
3. **Per-file progress comes from the engine's `DownloadProgress` event.** The engine
   emits it every `progressUpdateIntervalS` (default 5 s, unchanged) while files download,
   listing each file's `bytesDone` and `bytesTotal`, and an empty one when the last file
   finishes, so the newest event is the whole picture. `SyncthingCoordinator.downloadProgress()`
   reads its own type-filtered event subscription without waiting (`timeout=0`), keeps the
   newest event, maps engine folder IDs to Mississipeer folders, and starts the cursor over
   after 20 s without an event (an engine restart renumbers events).
   - A `TransferProgressModel`, separate from `SyncViewModel`, polls it every **2 s** only
     while a running, unpaused, receiving folder still needs bytes. Only the progress bars
     and the summary row observe it, so a progress tick redraws those views alone. It keeps
     only folders present in the privacy-filtered snapshot, so a hidden private folder's
     files never show (DEC-0033). It smooths a per-file rate from successive reports for
     each row's time left.
   - Rows waiting to download or downloading show a bar and "45% · 120 MB of 270 MB · about
     2 min" once the engine reports them; a folder row adds up the files inside it.
   - A summary row tops Folders (and a folder's root, for that folder) while anything
     downloads: files left (`needFiles`, newly in the snapshot), bytes left, speed, time left,
     and a bar against the most that was left in this run. Tapping it lists each file
     downloading now with its bar, and what is still waiting per folder.
4. **Only an iPad gets the sidebar.** iPhones keep tabs in every orientation, so turning
   sideways keeps the screen. AVKit's own full-screen button, inside the video, now also
   turns a landscape video sideways on iPhone (through the same `InterfaceOrientationLock`
   as DEC-0039), and turns back on leaving; inside Mississipeer's full-screen view it does
   nothing extra.
5. Each tab's tab bar background is always visible. The chip bar takes exactly its chips'
   height, with its vertical padding outside the scroll view, and never bounces vertically.
6. **Date Created** sorts by the file's creation date on this device; items not on this
   device have none from the engine and sort by modification date. The Mac table has a
   Date Created column.
7. **Finder color tags** are read from the `com.apple.metadata:_kMDItemUserTags` extended
   attribute ("Name\nN", N the color) during the off-main listing, on Mac, iPhone and iPad,
   and drawn as dots after the name. Tags with no color are left out.

## Consequences

- The Mac app and helper start even with a folder on a slow drive; the conflict count of
  such a folder appears once its background walk finishes.
- **Tags reach iPhone and iPad only if the file arrives with the attribute.** The engine
  does not carry extended attributes now: that needs its `sendXattrs`/`syncXattrs` folder
  options with a filter for the tag attribute, which `SyncthingFolderConfigurationDTO`
  (PeerSyncKit) does not model, and a whole-record PUT would reset. Carrying tags is
  therefore a separate PeerSyncKit change (DEC-0041) with its own sync-safety review.
  That change is [DEC-0045](DEC-0045-finder-tags-between-devices.md).
- Progress is as fresh as the engine's 5 s reports. Files too small to be reported finish
  between reports and never show a bar.
- `LocalMediaLibraryIndexer.currentState()` still reloads and decodes the whole library
  from SQLite on every coordinator refresh; with a large library this costs a noticeable
  part of each refresh. Not changed here.
- Not measured on a device: main-thread time during a real download, and the full-screen
  flow on a physical iPhone. The owner's use is the acceptance test.
- **Addendum, 2026-12-09: filtering by tag.** The browser's chip row ends with one chip
  per tag color used at the current level, in Finder's sidebar order. Several can be on;
  an item shows if it carries any of them, and the tags combine with the kind and
  Downloaded chips by AND. Tags filter folders too (a subfolder without the tag is
  hidden), because the point is to find tagged items, and finding tagged files deeper
  down would need a folder walk, which this record keeps off the drawing path. Items not
  on this device have no tags to read, so they are hidden while a tag is on. The choice
  is not remembered and is cleared on opening another folder, because tag colors differ
  per folder and a remembered tag would empty the next one.
- Tests: `DownloadProgressAndTagsTests` (conflict-count scheduling and the bounded walk,
  event parsing, rates and baseline, the summary, the progress line, Date Created sorting
  and listing, tag parsing and reading from a file, the tag filter).
