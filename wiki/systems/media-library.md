# System: Media Library and Playback

> Last reviewed: 2026-10-19

The media half of the product browses folders registered with sync. On macOS,
security-scoped indexing, FSEvents refresh, SQLite, and AVPlayer resume are real.
On iOS, joined folders registered under the app-owned
`Documents/Mississipeer` root receive a local library binding and are scanned;
they are rescanned after a folder finishes syncing. Arbitrary local-folder
ingestion is unavailable. The session queue, per-device mixed playlists, and
native viewers/controls are implemented; physical native-control acceptance
remains pending. Selective iOS acquisition, the gateway, and downloads remain
mock or unwired.

## Key files

| File | Role |
| --- | --- |
| `Mississipeer/Media/Indexing/AVFoundationMediaScanner.swift` | Recursive scan and metadata extraction |
| `Mississipeer/Media/Indexing/LocalMediaLibraryIndexer.swift` | Orchestration, library bindings, published state |
| `Mississipeer/Media/Indexing/LibraryFileMonitor.swift` | FSEvents (macOS) / no-op (iOS, rescans follow sync completion) |
| `Mississipeer/Media/Indexing/SecurityScopedLibraryAccess.swift` | Read-only bookmarks (iOS: container paths or Files-app bookmarks), reference-counted access |
| `Mississipeer/Core/Utilities/ApplicationContainerPath.swift` | Rebases stored iOS container URLs; path labels that hide the container |
| `Mississipeer/Media/Playback/MediaPlayerService.swift` | AVPlayer, checkpoint, resume |
| `Mississipeer/Media/Playback/PlaybackFeatures.swift` | Chapter, interruption, sleep-timer, and slideshow policies |
| `Mississipeer/Media/Playback/PlaybackQueue.swift` | Session order, shuffle, repeat, advancement |
| `Mississipeer/Media/Playlists/DatabasePlaylistManager.swift` | Persistent per-device playlists |
| `Mississipeer/Media/Playlists/PlaylistPlaybackSequence.swift` | Mixed order and occurrence-ID shuffle history |
| `Mississipeer/Features/Player/PlaylistEditorView.swift` | Playlist create/edit/reorder/remove UI |
| `Mississipeer/Features/Player/ImageSlideshowView.swift` | Image slideshow controls and lifecycle |
| `Mississipeer/Features/Player/NativeMediaViews.swift` | Native video, AirPlay route picker, Quick Look |
| `Mississipeer/Media/Formats/MediaFormatRegistry.swift` | The format-handler registry (DEC-0036): recognition, kind, indexing, viewer, playback URL |
| `Mississipeer/Media/Formats/NativeMediaFormatHandler.swift` | Apple native handler and the SVG handler |
| `Mississipeer/Media/Formats/FFmpegRepackagingHandler.swift` | FFmpeg probe and stream-copy into MP4 through the `mpf_` shim |
| `Mississipeer/Media/Formats/RepackagedMediaCache.swift` | Actor-owned cache of repackaged copies |
| `Mississipeer/Sync/Transfers/BackgroundDownloadManager.swift` | Real download engine, currently unwired |
| `Mississipeer/Sync/MediaGateway/MockMediaGateway.swift` | Gateway stub |
| `Mississipeer/Media/Playlists/MockPlaylistManager.swift` | In-memory playlists |
| `Mississipeer/Media/Previews/MediaPreviewCache.swift` | Actor-owned folder opt-ins, bounded disk cache and generation queue |
| `Mississipeer/Media/Previews/VideoPreviewGenerator.swift` | Async AVFoundation extraction and compressed JPEG policy |
| `Mississipeer/Features/Library/VideoPreviewRow.swift` | Thumbnail, hover (Mac) / context-menu (iPhone/iPad) contact sheet |

## Format handlers (DEC-0036)

- `MediaFormatRegistry.standard` holds, in order, the SVG handler, the Apple
  native handler and the FFmpeg repackaging handler. The scanner's default
  extractor, the player's playback URL, the image viewer's SVG choice and the
  iOS browser's file kinds all come from it. A new format is a new handler.
- Indexing asks every handler that recognises a file, in order, and keeps the
  first success; a native failure (`notPlayable`) falls through to FFmpeg.
- Playback: a file one handler recognises opens as that handler says (native:
  the file itself, with no extra I/O). When several recognise a time-based file,
  the first whose `canPlayDirectly` passes (AVFoundation `isPlayable`) wins,
  otherwise the last prepares it.
- FFmpeg handles `mkv`, `webm`, `avi`, `ts`, `m2ts`, `mts`, `flv` and `mka`. It
  copies the main H.264/HEVC video stream (HEVC tagged `hvc1`) and every AAC,
  AC-3, E-AC-3, MP3, ALAC or FLAC audio stream into an MP4 without re-encoding;
  missing or repeated decode times are made strictly increasing. Video in any
  other codec refuses the file rather than dropping its picture.
- `RepackagedMediaCache` writes copies to `Caches/Mississipeer/RepackagedMedia/`,
  keyed by SHA-256 of resolved path, size and modification date, through a
  `.partial` file renamed on success. It keeps the two most recently used copies,
  joins a second request for the same file, and cancelling the player's load
  (choosing another item, stopping) cancels the copy and removes the partial file.
  `MediaPlayerService.preparationProgress` drives the "Preparing Video…" view.
  The file-use lease stays on the original while the copy plays.
- `wmv`, `asf`, `rm`, `rmvb`, `divx`, `vob`, `ogv`, `ogm`, `ogg`, `oga`, `opus`,
  `wma`, `ape` and `wv` list as audio or video but no handler plays them yet.
- Not yet: thumbnails for repackaged formats, text subtitles, DTS/TrueHD audio
  conversion, streaming without a full copy, decoding older codecs.

## Scanning

- UTType conformance admits images, PDFs, 3D content, and text, spreadsheet,
  and presentation documents for Quick Look. Audio/video must be supported by
  AVFoundation and have a playable audio or video track, or be repackaged by the
  FFmpeg handler (above). The iOS folder browser
  opens a local audio/video file in the shared player by matching its resolved
  path to an indexed item (`FolderBrowserListing.mediaItem(at:in:)`), presented
  as a sheet over the browser; an unindexed file AVFoundation can play falls back
  to Quick Look, and one it cannot play shows an explanation. iOS video views
  allow automatic picture in picture from inline playback. Files must be regular
  files, not symlinks; hidden files and package descendants are skipped.
- A file whose size and modification date are unchanged is reused without
  re-reading metadata. Items get stable IDs across rescans; deleted files drop
  out, except rows already marked not on this device: a file made online only
  ([DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)) keeps its
  row, ID and playback position while it is away, and a file that comes back with
  the same path, size and date is matched to that row. `markOnlineOnly` records the
  paths for the current run, so a scan racing the removal treats them as not on this
  device before it looks.
- Metadata extraction runs in a task group bounded to 4 concurrent extractions;
  a per-file metadata failure keeps the previous item and increments a skipped
  count rather than failing the scan.
- A metadata title falls back to the filename without extension.
- New and reused items use file/track types: audio, video, image, PDF, 3D, or
  document. Historical DJ set/course/family enum values remain decodable, but
  filenames no longer assign those categories (DEC-0017).

Generated directories (`ProjectFolderRules.isGeneratedName`, such as `node_modules`) are
not entered in any library
([DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md)).

## Indexing and monitoring

- The production indexer shares the coordinator's configuration store and
  refuses ingestion of an unregistered root. Only registered libraries are
  monitored, scanned, published, and sent to the preview cache. Test indexers
  can omit this gate. Disconnect releases monitoring while retaining database
  history; re-add reuses the historical library and resume data.
- `LocalMediaLibraryIndexer.start()` is one-shot: registers/repairs bookmarks,
  acquires each local folder, installs the monitor and publishes, then starts the
  rescan of every library **without waiting for it** (`waitForStartupScan()` waits).
  Folders and Media call `start()`, and a second caller waits for the first; awaiting
  the scans let one stuck file on an external drive keep the Mac on "Sync off"
  with no folders (2026-11-21).
- Adding an arbitrary local folder (`addFolders`) is macOS-only. On iOS, that
  entry point binds only folders already registered with sync and contained by
  `ManagedFolderRoot`; this makes a share-key join browsable without offering
  local-only ingestion. The initial scan runs when the binding is created, and
  later scans follow a `syncing` → `idle` event.
- The indexer keeps the index in memory and is its only writer
  ([DEC-0053](../decisions/DEC-0053-media-index-read-once.md)). It reads the libraries once and a
  library's rows once, when its folder is registered. A scan compares its result with those rows
  and saves only the difference (`updateMediaIndex`); a failed save makes it read that library
  again. Positions are written by the player, so each refresh reads the few played rows
  (`loadPlayedItems()`). Never write `libraries` or `media_items` from elsewhere.
- `hasStarted()` tells the coordinator whether the index is loaded, so its first refresh shows the
  folders without waiting and settles the library bindings in one more refresh.
- On the Mac, several folders added together are scanned afterwards without making the caller
  wait (DEC-0048).
- State streams keep only the newest state, so a busy view skips to the latest one.
- The scanner remembers for each type and extension whether it is media, so
  `MediaMetadataExtracting.supports` must not depend on anything else about the file.
- Concurrent adds of one root share a single in-progress add, so a join and the
  coordinator's library binding cannot create two libraries. `start()` removes
  duplicate rows for one root, keeping the one bound to the sync folder and moving
  resume positions and playlist entries to it. It removes index rows only, never
  files, and defers a row whose user data has nowhere to move yet.
- SVGs are the one image kind drawn by WebKit, in image mode and with scripts off
  ([DEC-0028](../decisions/DEC-0028-svg-read-only-image-mode.md)).
- Rescans are coalesced, set a per-library status (`Up to date`, `Scanning…`,
  `Folder unavailable`, `Scan failed`), and always release access afterwards.
- The FSEvents stream holds the monitor weakly, so an event that arrives while the monitor goes
  away cannot crash the app.
- FSEvents latency is 1.0 s and notifications are trailing-debounced by 1.0 s;
  paths route to the owning library by exact root or `root + "/"` prefix.
- Library bookmarks are read-only security-scoped. Access is reference-counted,
  and stale bookmarks are re-created on register. The indexer and player share
  one access actor. On iOS a folder inside the app container needs no scope and
  stores no bookmark; a folder from the Files app keeps an iOS bookmark and is
  accessed through `startAccessingSecurityScopedResource`.
- iOS moves the app container on updates and reinstalls. Library roots and media
  `localURL`s saved inside an earlier container are rebased onto the current
  one whenever rows are read from the database
  ([DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)).
  macOS paths pass through unchanged. User-facing labels on iOS read
  "On this device › Documents/…" or show only the folder name, never the
  container path.
- Private mode (DEC-0033) needs no indexer filter: a library is shown only while
  its folder is in the snapshot (`MediaLibraryState.registered(in:)`), and the
  privacy-filtered snapshot leaves private folders out. `relocateLibrary(id:to:)`
  re-points a library after its folder moved by rename (iPhone/iPad privacy
  changes): it re-registers access and monitoring, keeps row IDs, playback
  positions and playlist entries, and rescans. A scan whose root no longer exists
  when it ends throws its result away, so a scan racing a move cannot drop rows.
- iOS has no FSEvents. When the coordinator's event stream reports a managed
  folder's `StateChanged` from `syncing` to `idle`, it rescans that folder's
  library (`SyncthingLibraryRescanTrigger`). macOS keeps FSEvents and does not
  use this path.

## Playback

- `LibraryViewModel` stores `filteredMedia`, `continueItems` and `folderGroups`,
  rebuilt only when items or filters change, and ignores sync snapshots that do not
  change which folders are registered
  ([DEC-0039](../decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md)).
- On iPhone and iPad, **Full Screen** presents the same `AVPlayer` in a cover and
  turns the interface with `requestGeometryUpdate`; the app delegate reports
  `InterfaceOrientationLock.mask`. The presenter holds the landscape/portrait choice
  because UIKit re-adds the cover's views on each turn, and the default orientations
  return once no full-screen view has reappeared 0.4 s after one disappeared
  (DEC-0039).
- AVKit's own full-screen button does the same for a landscape video on iPhone, through
  `FullScreenOrientationCoordinator` (the player view controller's delegate), and turns
  back when it closes. iPhones never switch to the iPad sidebar layout, which used to
  rebuild the screen when a large iPhone turned sideways ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)).
- Real `AVPlayer`; a local file is preferred, else an `http`/`https` URL whose
  host is not `.invalid`. Demo items are refused with an explanatory error.
- The saved resume position is clamped only to a known duration
  (`PlaybackResumePolicy`). Load awaits the asset's real duration before the
  restoring seek, so a zero or stale indexed duration never discards progress.
- Position is checkpointed every 5 s of playback advance, at item end, on
  failure, on pause, on load/stop, and when the app leaves the active scene
  phase.
- Each trigger captures its playback state before asynchronous persistence.
  Captured writes are serialized in trigger order, so a delayed earlier restore
  cannot overwrite a newer seek. Load and stop wait for the old item's final
  captured checkpoint before replacing or clearing the selection.
- `PlaybackQueue` is a session queue over the registered audio/video catalogue.
  Natural completion checkpoints zero before advancing. Shuffle visits each
  item once per cycle; repeat-one restarts; repeat-all wraps. Next/Previous and
  queue selection work. Documents never auto-advance.
- Persistent playlists retain ordered `PlaylistItem.id` occurrences, including
  intentional duplicate media references. Playback skips unavailable entries
  without deleting them; mixed navigation opens each selected item in AVPlayer
  or the existing Quick Look/native viewer. Editing the active occurrence keeps
  its media and checkpoint intact and anchors the next traversal in the edited
  playlist ([DEC-0019](../decisions/DEC-0019-device-local-playlists-and-media-controls.md)).
- Shuffle also applies to the active playlist. It visits each available entry
  occurrence once per cycle, and Previous followed by Next reuses the same
  history. History is bounded to one playlist traversal. Edits and availability
  changes prune removed/unavailable occurrences from active traversal while
  retaining the saved playlist references; newly available entries join the
  pending randomized order. Repeat One repeats the current timed item on natural
  completion; explicit Next continues and stops at the cycle end.
- Audiobook rate choices are 0.75×, 1×, 1.25×, 1.5×, and 2×. Chapter navigation
  reads AVFoundation chapter metadata; Previous restarts the current chapter
  only after more than three seconds within it. A one-shot sleep timer offers
  15/30/45/60 minutes, replacement cancels the earlier timer, expiry pauses and
  checkpoints, and stop cancels the timer.
- Image slideshows advance every five seconds. They stop on viewer dismissal or
  when the scene becomes inactive, and do not automatically restart. On iOS the
  inline image is a bounded (2048 px) ImageIO thumbnail; Full Screen opens
  Quick Look for zoom. Documents open in full-screen Quick Look on iOS, with a
  card left in the player to reopen them, so no zoomable preview is nested in
  the player's scroll view. macOS keeps the inline Quick Look views.
- Native AVKit video views enable fullscreen and PiP. AVRoutePickerView handles
  AirPlay; AVPlayerItem selection groups drive embedded subtitle/audio menus.
  Empty track groups explain that the file has no matching tracks. Quick Look
  previews images, PDF, supported 3D, and other documents under held library
  access. iOS declares audio background mode and selects the playback audio
category on load, but activates the session only when playback starts and
deactivates it (notifying other apps) when the queue ends or playback stops;
  interruption pauses/checkpoints and resumes only when the same media item and
  load generation remain eligible and the OS permits. Explicit pause, new load,
  stop, sleep-timer expiry, and output-route loss invalidate pending resumption;
  stale interruption-end events do not alter a new item. A new load or stop
  clears old Now Playing metadata and disables remote commands immediately.
  Removing the active output route pauses/checkpoints. Now Playing metadata and
  native remote commands cover play/pause, skip, seek, rate, and playlist
  traversal. `MediaPlayerService` is the only Now Playing writer: the iOS
  `AVPlayerViewController` has `updatesNowPlayingInfoCenter` disabled. Embedded
  audio cover art is decoded off the main actor to a 600 px thumbnail and shown
  in the player and as Now Playing artwork.
  Physical AirPlay/PiP/track/background/lock-screen acceptance is pending.
- Cross-device playlists and resume remain V2. Playback still uses AVPlayer and
  `MediaPlaybackManaging`; no codec engine or unsupported format claim is added.
- Player state observes all service updates. Loading/stop operations reject stale
  async completions. Scrubbing is protected from periodic position updates. An
  explicit seek also owns the service position until AVPlayer reports that
  seek complete or superseded, so a stale periodic tick cannot overwrite and
  checkpoint the earlier position.
  After the first `prepare()`, the indexer and sync streams keep the player
  model current; revisiting the Player or selecting an item already in the model
  does not reload the whole database snapshot.

## Grid and Cover Flow thumbnails

`Features/Library/LibraryLayouts.swift` holds `LibraryLayout` (per-filter layout,
stored as a JSON map in UserDefaults `libraryLayoutsByFilter`), `MediaGridView` and
`CoverFlowView`. `Media/Previews/MediaThumbnailLoader.swift` is an actor shared via
`AppContainer.mediaThumbnails`:

- it asks `QLThumbnailGenerator` for one still per local file, under
  `SecurityScopedLibraryAccess` and a `.documentPreview` file-use lease;
- it caches up to 300 `CGImage`s in memory, keyed by item ID, size, modification
  date and pixel size, and writes nothing to disk;
- concurrent requests for one key share a task, and online-only items are never read.

Cover Flow draws only 7 covers each side of the middle. See
[DEC-0035](../decisions/DEC-0035-media-grid-and-cover-flow.md).

## Optional video previews

The Library's On This Device availability selection combines with type/search filters and
uses `isAvailableLocally` while excluding demo content. It is a browsing filter,
not a storage policy. File availability remains based on the catalogue record.

`AppContainer` shares one `MediaPreviewCache` actor between the indexer and
Library UI. The indexer supplies all indexed items to the cache whenever they
change. An enabled library-folder generates previews for every local video,
independently of which rows the UI displays. The folder preference defaults off.
The worker uses reference-counted security-scoped access, checks source size and
modification time before/after extraction, and rejects paths outside that root.
Only one video is processed at a time; disabling/clearing cancels the worker and
rejects its late results before a new worker starts. Per-file failures preserve
the media index and provide a retry action.

AVFoundation asynchronously samples at 10%–90% in 10-point increments, with
the track transform applied and zero time tolerance. The first frame doubles
as the thumbnail; a static nine-frame contact sheet appears on hover/long press.
The policy is maximum edge 160 px, JPEG quality 0.25 (fallbacks 0.15/0.08),
12 KiB/frame, 160 KiB/JSON bundle and 64 MiB for the cache. UUID preferences,
opaque cache names, source-version invalidation, oldest-accessed eviction, and
clear-cache refill suppression are specified in
[DEC-0016](../decisions/DEC-0016-optional-video-previews.md).

The cache lives outside shared/watched folders and never writes source files,
sync configuration, or playback data. Clear preserves the folder opt-ins and
resume state. A new explicit preview request or re-enabling the folder can
regenerate cleared/evicted previews. OS-purged or corrupt entries are unavailable
until regeneration. Frames are small; disk access stays in the actor.

**Online-only generation/transport is not implemented.** The eventual peer
holding a video must send preview images independently of the video's selective
sync state. Neither filenames nor images have been added to signed manifests.

## Real vs mock

| Capability | Status |
| --- | --- |
| local folder indexing, metadata, playback, resume | Real, wired |
| SQLite media index + playback state | Real, wired |
| macOS FSEvents rescan | Real, wired |
| Type/availability/search/sort filters; optional local video previews/cache | Real, wired; physical interaction checks pending |
| Session queue, shuffle/repeat, natural advancement | Real, wired and unit-tested |
| Native viewers, AirPlay/PiP, embedded track selection, iOS audio session | Wired; physical acceptance pending |
| Persistent local mixed playlists, viewer routing, and occurrence shuffle | Real, wired and unit-tested; no cross-device sync |
| Chapter controls, playback rate, sleep timer, slideshow | Real, wired and unit-tested |
| Now Playing metadata/remote commands; interruption and route policy | Wired and unit-tested; physical acceptance pending |
| background downloads (`BackgroundDownloadManager`) | Real code, **never instantiated**; `MockDownloadManager` is injected |
| media gateway | Mock scaffolding; Preferences now reports the real media index instead |
| Downloads UI / Home screen | Compiled but unreachable from navigation |

## iOS vs macOS

| Capability | macOS | iOS |
| --- | --- | --- |
| add/index folders | yes; user-selected roots must register with sync first | indexes joined sync folders under the managed root; no arbitrary local-folder picker |
| FSEvents rescan | yes | no; rescans follow sync completion |
| security-scoped bookmarks | real, read-only | container paths or Files-app bookmarks |
| stored container paths | unchanged | rebased onto the current container |
| AVFoundation scan + AVPlayer playback | yes | yes |
| full screen that turns the interface sideways | no (AVKit's own full screen) | yes, `VideoFullScreenView` + `InterfaceOrientationLock` (DEC-0039); AVKit's button too on iPhone (DEC-0044) |
| background downloads | compiled | compiled but unwired |

Adding arbitrary sync folders, creating shares, and accepting pending offers
remain macOS-only. iPhone and iPad can join a share key into managed storage;
those registered folders are indexed locally after joining and rescanned when
their transfer completes.

## Timing constants

| Constant | Value |
| --- | --- |
| Player time observer | 0.5 s |
| Automatic checkpoint delta | 5 s |
| FSEvents latency / debounce | 1.0 s / 1.0 s |
| Concurrent metadata extractions | 4 |
| SQLite `busy_timeout` | 5000 ms |

There is no periodic library-rescan timer.

## Known gaps

- iOS cannot add arbitrary local media folders or fetch online-only media. It
  indexes content from registered share-key folders under `ManagedFolderRoot`;
  no local-folder picker or gateway/download path is available.
- Downloads and the gateway are scaffolded against mocks in shipping paths
  (`AppContainer`).
- `BackgroundDownloadManager` carries TODOs for relaunch task restoration, the
  iOS background-URLSession delegate bridge, and a File Provider extension.
- `HomeView`/`HomeViewModel` and `DownloadsView` are compiled but unreachable.
- Playlist CRUD uses targeted auxiliary snapshot transactions, never the
  delete-and-rewrite `saveSnapshot` path. Playlist/resume state remains local;
  cross-device synchronization is V2.
- No online-only file catalogue or peer preview transport; preview-before-sync
  remains required V1 work alongside selective sync.

## Tests

- `MississipeerTests` — availability precedence, sample-data demo marking,
  playback-state round trip, scanner classification/stability, transient
  metadata failure, bookmark refresh/reference counting, FSEvents routing,
  restore/checkpoint/reject-demo, playlist mock, download mock lifecycle,
  downloads view-model removal.
- `MediaPreviewTests` — downloaded filter composition; off-by-default previews,
  whole-folder generation, cache invalidation/eviction/corruption, clear/disable
  races, playback preservation, real AVFoundation JPEG generation.
- `MediaExperienceTests` — type/filter composition, session queue/repeat/shuffle,
  completion advancement, sync registration, schema upgrade/refusal,
  disconnect/re-add playback preservation, and native Library layout renders.
  Native control acceptance is separate.
- `IOSReviewFixTests` — scene-phase intent, Keychain group normalization,
  container path rebasing and labels, resume clamping including an unknown
  duration, sync-completion rescan triggers, managed-root media indexing, and
  bounded artwork decoding.
- `PlayerMediaFeatureTests` — SQLite playlist relaunch and device isolation,
  mixed/duplicate entry traversal, unavailable-root retention, viewer routing,
  deterministic occurrence shuffle/history/repeat/edit reconciliation,
  playlist retry after refresh failure, edits with checkpoints, chapter/timer/
  slideshow policies, interruption generation/invalidation, stale Now Playing
  cleanup, and remote command metadata/actions.

## Related

- [`../roadmap/ROADMAP.md`](../roadmap/ROADMAP.md) — Phases 3, 4, 5, 8.
- [`../decisions/DEC-0011-non-destructive-sync.md`](../decisions/DEC-0011-non-destructive-sync.md)
