# Library and Playback

The **Media** section has two tabs: **Library** opens media from sync-registered
folders, and **Now Playing** holds the player and playlists. Add folders on Mac
or join a share key on iPhone/iPad. Indexing is recursive and refreshes as files
change or finish syncing.

## Adding a library folder (macOS)

1. Choose **Add a Folder** from the large **+** at the top of the sidebar, or from an empty Media or Folders screen.
2. Choose a folder. It is registered with sync as Send Only before ingestion;
   this also works while background transfers are disabled. There is no
   standalone local-only library option.
3. The app stores read-only security-scoped access and recursively indexes
   supported media. Hidden files, package descendants, and symlinks are skipped.
4. Share the folder with a paired device or create a share key from its details
   when ready. A folder without recipients has nothing to transfer.

**Type** filters Audio, Video, Images, PDF, 3D Models, and Documents using actual
file/track types. Filenames such as “course” or “family” no longer assign a
category. Audio/video must be playable by AVFoundation; images, PDFs, supported
3D files, and documents open with Quick Look. MKV, WebM, AVI, MPEG-TS
(`.ts`, `.m2ts`), FLV and MKA files play too when their video is H.264 or HEVC and
their audio is AAC, AC-3, E-AC-3, MP3, ALAC or FLAC, which covers most MKV files.
The first time you open one, Mississipeer copies it into a format the player
accepts, which shows **Preparing Video…** and takes a few seconds for a large file.
The original is not changed; the copy needs free space equal to the file's size
and only the two most recent copies are kept. Picture in picture, AirPlay, track
choice and your position work as for any other video. Other formats (VP9, WMV,
older DivX and Xvid video, Ogg/Opus/WMA audio) are not in Media yet; opening one
from the iPhone/iPad folder browser says so. On iPhone and iPad, audio and video
opened from Folders play in this same player, with picture in picture.

**Availability** is independent: Any Availability, On This Device, or Available
from Devices. It combines with Type and search, and does not select or download
files. **Sort** offers Title, Recently Played, and Recently Changed within
folder groups. A Continue Watching or Listening section shows saved positions.

Scanning and unavailable/failed folders have explicit status and retry actions.
An empty library offers Add a Folder; empty filtered results offer Clear Filters.

## Downloaded-only browsing and video previews

- Choose **Availability → On This Device** to hide items without a local copy.
  This replaces the downloaded-only toggle and combines with Type and search.
  It includes files originally present on this device, not just received files.
- Open **Video Previews** and enable the folder you want. Thumbnails and video
  previews are off by default for each folder, include its nested folders, and
  apply to all its indexed local videos even when a filter hides them.
- A small thumbnail appears beside each video after generation. Hover over its
  row on Mac to see a sheet of nine frames from 10% through 90% of the video. On
  iPhone/iPad, long press the row and choose **Show Video Preview** from its
  menu; the sheet opens at half height and can be dragged to full height.
- Images are heavily compressed JPEGs, at most 160 pixels on their longest
  edge and 12 KiB per image. Total disk cache use is capped at 64 MiB.
- **Video Previews → Clear Video Preview Cache** removes the cached images.
  Videos, sync selections, and saved playback positions stay intact. Folder
  opt-ins remain enabled; previews return on an explicit preview request or
  when the folder option is enabled again, rather than immediately refilling.

This build generates previews from **local videos only**. Previewing an
online-only file before choosing to sync it is planned with selective sync and
a peer preview transport; enabling previews does not download remote movies.
The iOS interaction still needs a physical-device check with acquired media.

## Playback

- Open media from the Library; Player's Queue also selects audio/video.
- Playback uses AVPlayer. Local files are played directly; an `http`/`https`
  URL can be played when no local copy exists.
- Position is saved automatically every few seconds and on pause, item end, and
  app backgrounding, and is restored when you reopen the item. A saved position
  is kept even when the file's length is not yet known, and is limited only to
  the file's real length once it loads.
- Demo/sample content is explicitly marked unavailable and cannot be played.
- Selecting audio/video starts it; selecting an image, PDF, 3D model, or document
  opens the native preview. On iPhone/iPad, documents open full screen in Quick
  Look and **Open Document** reopens them; images show inline, with **Full
  screen** for zooming. SVGs show inline read-only on Mac, iPhone and iPad: scripts
  and external images in them do not run or load, and they have no **Full screen**
  ([DEC-0028](../decisions/DEC-0028-svg-read-only-image-mode.md)). Playing an item switches to **Media → Now Playing**; the
  Library tab returns to the catalogue. A mini-player keeps audio/video controls
  available everywhere except Now Playing; clicking it opens Now Playing. On
  iPhone/iPad it sits just above the tab bar.
- Audio shows its embedded cover art in the player and on the Lock Screen when
  the file has any. On iPhone/iPad, choosing an item does not interrupt another
  app's audio until you press Play. When playback stops or the queue ends,
  other apps can resume their audio.
- The session queue includes registered, available audio/video. **Queue** shows
  its order and lets you choose an item. Completion advances; Shuffle visits
  each item once per cycle, Repeat One restarts, and Repeat All wraps. Explicit
  Next advances even in Repeat One; Previous restarts after three seconds or
  selects the preceding queued item. Documents are excluded from auto-advance.
- **AirPlay** opens the native output picker. Video's native controls provide
  fullscreen and PiP where supported. On iPhone and iPad, **Full Screen** under a
  video turns it sideways to fill the screen, even with portrait orientation lock on.
  On iPhone the full-screen button inside the video does the same for a landscape video.
  In full screen, the rotate button switches between sideways and upright, and the
  other button returns. Leaving full screen, or the queue moving on to audio, turns
  the screen upright again. **Subtitles** and **Audio** choose tracks
  embedded in the file; menus explain when no matching tracks exist. External
  subtitle files are not imported. Physical native-control acceptance is pending.
- **Playlists** are stored on this device. Create, rename, add mixed media,
  reorder, and remove entries from the Player. **Add Media** opens a searchable
  list (titles, artists, albums, file names); each tap appends one entry.
  Cancelling, or swiping the editor away, asks before discarding unsaved
  changes. Duplicate entries are allowed.
  Play starts with the first available entry; Next/Previous preserve playlist
  order while skipping unavailable files without removing their saved entries.
  Shuffle visits each available playlist entry once per cycle and keeps the same
  Previous/Next history; Repeat All begins another cycle, while Repeat One
  repeats a timed item on completion. Explicit Next advances in Repeat One.
  Audio/video use AVPlayer, while images and documents open their native viewer.
- Audiobooks can choose embedded chapters and jump to the next/previous chapter.
  Previous restarts the current chapter after more than three seconds of it;
  otherwise it selects the preceding chapter. Playback speed offers 0.75×, 1×,
  1.25×, 1.5×, and 2×. Sleep timers pause and checkpoint after 15, 30, 45, or
  60 minutes; choosing another timer replaces the first, and Cancel clears it.
- Image slideshows advance every five seconds after **Start slideshow**. They
  stop when the viewer closes or the app scene becomes inactive and do not
  restart automatically when the app returns.
- iOS Now Playing, lock-screen, and Control Center controls provide playback,
  skip, seek, and speed commands for AVPlayer items. An audio interruption
  checkpoints and pauses; it resumes only when the same item/load remains
  eligible and the OS allows resuming. A manual pause, new load, stop, sleep
  timer, or output-route loss cancels pending resumption, and a stale interruption
  event cannot affect a newly started item. Starting a new load clears the old
  track from Now Playing immediately. Removing the current audio output pauses
  and checkpoints.
  Device-specific route, interruption, background-audio, AirPlay, and lock-screen
  acceptance remains pending.
- Mac shortcuts: Command-1 shows Folders and Command-2 Media; Command-F searches;
  Command-O adds a folder; Command-K enters a key; Command-Comma opens Settings; Space toggles playback; Command-Left
  skips back 15 seconds; Command-Right skips forward 30 seconds;
  Command-Shift-Left/Right selects previous/next.
- Settings offers System, Light, and Dark appearance.

Playlists and resume are local to this device. Cross-device playlist/resume
synchronization remains V2. On iOS, a joined share creates a media library only
for its registered folder inside `Documents/Mississipeer`; the index refreshes
when the folder finishes syncing. Arbitrary local folders, selective downloads,
and online-only media browsing are unavailable. Real-device background
playback has not been accepted.

## List, Grid and Cover Flow

The switch at the top of Media changes the layout
([DEC-0035](../decisions/DEC-0035-media-grid-and-cover-flow.md)):

- **List:** the rows you already know, with Continue Watching or Listening.
- **Grid:** square artwork under each folder's heading. Audio and video you have started
  show a progress bar; online-only items show a cloud.
- **Cover Flow:** the item in the middle faces you, the rest turn away to each side. Drag
  or swipe to flip through, tap or click a side cover to bring it to the middle, and tap
  the middle cover or **Play** to play it. On the Mac the arrow keys move too.

Each type remembers its own layout: by default Audio opens in Cover Flow, Video and
Images in Grid, and the rest as a list. Artwork is drawn by the system from the file
itself (a photo, a video frame, a PDF page, album art) and only for files on this
device. Nothing is saved to disk.

## Private folders in Media

Media shows a private folder's items only while Private is unlocked: use the
**lock** at the top of Media or Folders. While locked, its items are left out of
the library, search, filters and playlists, and anything playing from it stops.
Playback positions are kept. See
[Private folders](sync-and-devices.md#private-folders).

## iOS limits

On iPhone and iPad the Library and Player work for content already available.
Join a share key from **Folders**; its files are stored under
`Documents/Mississipeer` and indexed in Media as they arrive. Keep Mississipeer
open while the folder syncs. There is still **no way to add an arbitrary local
folder, selectively download files, or browse online-only media**.

## Where the library database lives

The media index and playback states are stored in
`~/Library/Application Support/Mississipeer/Mississipeer.sqlite`. Removing a
Library binding while sync is active causes it to be restored. Disconnecting
a folder hides its media without deleting its files, index, or saved positions;
adding the same root again reuses its history.

## Related

- Design: [`../systems/media-library.md`](../systems/media-library.md)
- Persistence: [`../systems/persistence.md`](../systems/persistence.md)
- Player policy: [`../decisions/DEC-0019-device-local-playlists-and-media-controls.md`](../decisions/DEC-0019-device-local-playlists-and-media-controls.md)
- V1 roadmap: [`../roadmap/ROADMAP.md`](../roadmap/ROADMAP.md)
