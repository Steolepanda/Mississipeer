---
id: DEC-0039
status: accepted
date: 2026-11-27
---

# DEC-0039 — Keep the main thread free while downloading; filter chips; full-screen video

## Context

On 2026-11-27 the owner reported:

- right after starting a download on iPhone the app froze for a few seconds and
  would not scroll. They want to swipe to download, scroll fast, swipe again, and
  keep going;
- scrolling was not smooth while a video downloaded;
- they wanted a **Show only downloaded files** option in folders, and a filter bar
  that scrolls sideways instead of a filter button;
- they wanted a video rotate control like short-video apps: one tap turns a
  landscape video sideways to fill the screen.

What the code was doing while a download ran:

- The coordinator republishes the snapshot after every refresh, several times a
  second during a sync, and often with nothing changed. Each snapshot went to every
  `SyncViewModel` and `LibraryViewModel`.
- `LibraryViewModel` reassigned the whole library (`media`, `libraries`, `statuses`)
  on **every** snapshot, though a snapshot almost never changes which folders are
  registered. `filteredMedia`, `continueItems` and `folderGroups` were computed
  properties, and `LibraryView` read them five times per redraw, each a full filter
  and `localizedStandardCompare` sort. A `TabView` keeps the Media tab alive, so this
  ran while the user was in Folders. With thousands of items this alone could take
  hundreds of milliseconds of main-thread time per snapshot.
- Each swipe toggled `SyncViewModel.isWorking` twice, redrawing every observing view,
  though no view shows it for per-item actions.
- The iPhone/iPad browser merged, filtered and sorted the folder on the main thread
  whenever the chosen paths changed, which a swipe does at once.
- The browser's refresh key held whole percents of progress, so a large download
  reloaded every few seconds: each reload asks the engine for the remote listing,
  up to 5 need pages and 40 per-file lookups, competing with the download.

## Decision

1. **Drop what did not change.** `SyncViewModel` ignores a snapshot equal to the one
   it has. `LibraryViewModel` re-applies the library only when the folders that
   decide registration (library ID and local path of each synced folder) change, and
   publishes a property only when its value changed.
2. **Compute library lists once per change.** `filteredMedia`, `continueItems` and
   `folderGroups` are stored, rebuilt when the items or a filter change. Grouping
   keeps the sorted order, so groups are not sorted again.
3. **Per-item actions do not publish `isWorking`.** `perform(showsProgress: false)`
   is used for download and Remove Download.
4. **The iPhone/iPad browser arranges off the main thread.** The merge, filter, sort
   and search run in one pure function, `FolderBrowserListing.arrangement`, in a
   detached task; a newer arrangement cancels an older one. A swipe to download marks
   the row **Waiting to download** at once, before the engine answers. Rows are an
   `Equatable` view, so a redraw skips rows whose item and text did not change.
5. **The refresh key uses tenths of progress and the activity phase** (idle,
   indexing, receiving file list, downloading) plus whether anything is still needed,
   instead of whole percents. A finished download still reloads, through the phase.
   The 1 s coalescing of DEC-0038 is unchanged.
6. **Filters are chips.** iPhone, iPad and Mac show a row of chips that scrolls
   sideways: **Downloaded**, then **All**, **Folders Only**, **Audio**, **Video**,
   **Images**, **Documents**. **Downloaded** is a separate toggle that combines with
   the kind, and shows only items on this device, subfolders included. It is hidden
   while everything in the folder is already here, unless it is on. Both choices are
   remembered on the device (`folderBrowserFilter`, `folderBrowserDownloadedOnly`).
   On iPhone/iPad the top-right menu now only sorts.
7. **Full-screen video on iPhone/iPad.** A **Full Screen** button under the video
   opens the same `AVPlayer` in a full-screen cover. A landscape video turns the
   interface to landscape even with the portrait orientation lock on, through
   `UIWindowScene.requestGeometryUpdate` and an app delegate that reports the allowed
   orientations (`InterfaceOrientationLock`). A rotate button switches between
   landscape and portrait; the other button leaves full screen. The inline view shows
   black while full screen has the player, so there is one video surface.
   - UIKit removes and re-adds the presented hierarchy while the interface turns, so
     SwiftUI calls `onAppear`/`onDisappear` mid-rotation. The orientation choice is
     therefore held by the presenting view, `onAppear` only re-applies it, and the
     interface returns to its normal orientations only when no full-screen view has
     reappeared 0.4 s after one disappeared.
   - That check also covers a cover that SwiftUI removes without calling `onDismiss`,
     seen when the queue moved from a video to an audio item.

## Consequences

- Rows can show a state up to one coalesced reload behind the engine, as before. A
  download's row turns **Downloading** at the next reload rather than at the next
  whole percent.
- The library re-filters when a snapshot changes registration. Playback checkpoints
  and rescans still re-filter, once each.
- Full screen forces orientation only on iPhone and iPad. Where the scene cannot turn
  (an iPad in Split View or Stage Manager) the request fails harmlessly and the video
  fills the window as it is.
- Not measured: main-thread time on a device with a large folder and a large library.
  The owner's report is the acceptance test.
- Tests: `FolderBrowserSortTests` covers the downloaded-only filter and the one-pass
  arrangement. The Media and library tests that read the stored lists still pass.
