---
id: DEC-0035
status: accepted
date: 2026-11-21
---

# DEC-0035 — Media offers List, Grid and Cover Flow with in-memory QuickLook thumbnails

## Context

On 2026-11-21 the owner asked for a grid view and Cover Flow beside the Media
list. Media had no artwork for items. The only images were the opt-in video
preview frames ([DEC-0016](DEC-0016-optional-video-previews.md)), which are off by
default and cached on disk.

## Decision

- **Three layouts** sit in a segmented control in the Media toolbar. **Each type
  filter remembers its own layout** on this device (`libraryLayoutsByFilter` in
  UserDefaults, a JSON map). Defaults:
  - Audio: Cover Flow;
  - Video and Images: Grid;
  - everything else: List.
- **Grid:** square tiles under the same library/folder headings as the list. Each
  tile has a progress bar for started audio or video, and a cloud badge for
  online-only items.
- **Cover Flow:**
  - Covers are placed from their distance to the middle and turned up to 55° with
    perspective, in a drag-driven stack, not a scroll view.
  - Drag, click or tap a side cover, the chevrons, or the Mac's arrow keys to move.
    Tap the middle cover or **Play/Open** to play.
  - Only 7 covers each side are drawn, so long libraries stay light.
  - It uses nothing newer than macOS 13 or iOS 17.
- **Artwork comes from QuickLook** (`QLThumbnailGenerator`), which draws photos,
  video frames, PDF pages, embedded album art and documents on both platforms.
  `MediaThumbnailLoader`:
  - reads only files on this device;
  - reads under the library's access and a file-use lease, so a download being
    removed is never held open (DEC-0032);
  - keeps at most 300 thumbnails in memory and writes nothing to disk.

  Online-only items show their kind's symbol.
- The list, filters, search and sort are unchanged. The grid and Cover Flow show
  the same filters as compact menus.

## Consequences

- DEC-0016 is unchanged. Thumbnails are not the opt-in video previews: they are
  one still per local file, made on demand and dropped when the app quits.
- Thumbnails cost a QuickLook render per visible local file the first time it is
  shown in a session.
- Private folders (DEC-0033) are excluded from every layout, because all three
  read the same filtered items.
- No schema, format or sync change. No new timing constant: 300 is a memory
  bound, not an interval.
