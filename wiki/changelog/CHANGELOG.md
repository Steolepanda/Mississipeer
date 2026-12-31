# Changelog

All notable changes to Mississipeer. Detailed verification history lives in
`../evidence/`; this file is the summary of record.

The format follows Keep a Changelog; the project is pre-1.0 and phases are named
explicitly rather than by semantic version.

## Unreleased — Selective sync for any folder (2026-12-31)

- **Changed:** build number 7, for v0.2.0-beta.7
  ([release notes](../../docs/release-notes/0.2.0-beta.7.md)).
- **New (Mac, iPhone, iPad):** **Turn On Selective Sync…** for a folder that downloads everything,
  also one added on this device and after **Download Everything**. Nothing is removed until you
  choose it ([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md)).
- **New (Mac, iPhone, iPad):** a small cloud after the name marks folders with selective sync in
  the folder list, also while sync is stopped.
- **Fixed (Mac):** the ⋯ button could not be seen on a selected folder row.
- **New (Mac):** the folder list has a **Size** column, with how much of a selective folder is on
  this Mac; sorts by name, status or size; and shows numbers on its tabs. **Share** on a row is
  now only an icon.
- **New (Mac, iPhone, iPad):** group headings show how many folders are syncing or need attention.
- **Changed (Mac, iPhone, iPad):** a folder with none of its devices online says so instead of
  showing a plain green "Up to date".
- **Changed:** devices tell each other whether they keep a whole folder, and a file is removed only
  while such a device is connected. Update the other devices before removing files from a folder
  added on this one.
- Checks: evidence.

## Unreleased — Sync Direction in the folder list (2026-12-29)

- **Changed:** build number 6, for v0.2.0-beta.6
  ([release notes](../../docs/release-notes/0.2.0-beta.6.md)).
- **New (Mac):** each folder line shows its **Sync Direction** on this Mac: Receive Only, Send Only
  or Two-Way. In a narrow window it is under the name, next to the peer count.
- Checks: evidence.

## Unreleased — Seven everyday improvements for the Mac (2026-12-28)

- **Changed:** build number 5, for v0.2.0-beta.5
  ([release notes](../../docs/release-notes/0.2.0-beta.5.md)).
- **New:** **Compare Versions…** shows two versions of a file side by side, with **Keep This One**
  and **Keep Both** ([DEC-0055](../decisions/DEC-0055-compare-two-versions.md)).
- **New:** a menu bar icon with the state, speeds, Pause All and the last changes
  ([DEC-0059](../decisions/DEC-0059-menu-bar-icon.md)).
- **New:** notifications for two versions, a folder that stops syncing, an offered folder and a
  large finished download ([DEC-0058](../decisions/DEC-0058-notifications.md)).
- **New:** ⌘1 Folders, ⌘2 Media, ⌘F search, ⌘K enter a key, and Add Folder… (⌘O) in the File menu.
- **New:** **Recent Changes** lists what arrived, changed or was deleted, and from which device
  ([DEC-0057](../decisions/DEC-0057-recent-changes.md)).
- **New:** files that another device replaces or deletes are kept for 30 days and can be restored
  ([DEC-0056](../decisions/DEC-0056-keep-old-versions.md)). On by default; uses disk space.
- **Changed:** a folder on an unplugged drive reads **Drive not connected** and no longer needs
  attention ([DEC-0054](../decisions/DEC-0054-unplugged-drives.md)).
- **Fixed:** a possible crash when the file watcher went away while files changed.
- Checks: evidence.

## Unreleased — Settings shortcut (2026-12-28)

- **New (Mac):** **Mississipeer → Settings…** (⌘,) goes to Settings, and opens a window first if
  none is open. It does nothing while a sheet is open, so that what you typed there is not lost.

## Unreleased — Media index launch cost (2026-12-28)

- **Fixed:** with many folders the app used several processor cores for minutes after launch,
  because it read the whole media index again for every folder. It now reads it once and saves
  only what changed: 17 s of CPU instead of 440 s with 69 folders and 147,535 files
  ([DEC-0053](../decisions/DEC-0053-media-index-read-once.md),
  evidence).
- **Fixed:** Folders no longer says "Sync off" and "Add your first folder" while the media index
  loads.

## Unreleased — Dock icon status and activity (2026-12-28)

- **New (Mac):** Settings → **Dock Icon**. The icon can turn green, orange, gray or red with the
  sync state, and show a graph of download and upload speeds. Off by default. An unplugged drive
  or SD card is not shown as a problem ([DEC-0052](../decisions/DEC-0052-dock-icon-status.md),
  evidence).

## Unreleased — Export a group to a file (2026-12-26)

- **New (Mac, iPhone, iPad):** export a color group, or all folders, to one `.mississipeer`
  file, with an optional password. Opening it on another device adds every folder at once, in
  the same color group; on a Mac into one place you choose
  ([DEC-0051](../decisions/DEC-0051-export-a-group-to-a-file.md)).
- Verified with two real engines on one Mac and in the iPhone Simulator
  (evidence). Not yet tried between real devices.
- **Changed:** build number 4, for v0.2.0-beta.4
  ([release notes](../../docs/release-notes/0.2.0-beta.4.md)).

## Unreleased — Mac app updates (2026-12-26)

- **New (Mac):** **Mississipeer → Check for Updates…**, and **Updates** in Settings: the version,
  automatic checks and automatic installation. The downloaded beta updates itself from a signed
  feed; copies built from Xcode say that they do not
  ([DEC-0050](../decisions/DEC-0050-mac-app-updates.md)).
- **Changed (Mac):** after an update, the helper that syncs without the app is restarted once.
- Verified with a whole update of a test app (evidence).
  Published on 2026-12-26 as v0.2.0-beta.3, with the first update feed.
- **Changed:** `scripts/export-public` refuses a file that is a private key.
- **Changed:** build number 3, for v0.2.0-beta.3
  ([release notes](../../docs/release-notes/0.2.0-beta.3.md)).

## Unreleased — Several folders at once, Git history, more colors (2026-12-25)

- **New (Mac):** drop or choose several folders and add them as one color group, with one
  direction and the paired devices to share with. A folder of projects is split into its
  projects ([DEC-0048](../decisions/DEC-0048-several-folders-at-once.md)).
- **New (Mac):** **Accept All…** for offered folders, and **Use Existing Files** for a share
  key. A copy that is already there is not downloaded again. Accepted projects now get the
  skip rules too.
- **New (Mac):** project folders carry a copy of their Git history, with **Save Now** and
  **Restore** in Project Settings ([DEC-0049](../decisions/DEC-0049-git-history-copies.md)).
- **Changed:** more caches are skipped in projects; suggestions show sizes and warnings and
  read nested `.gitignore` files. Nine more group colors, on every platform.
- **Fixed:** a folder whose saved address had no slash at the end could not be held, paused or
  checked by an agent. This also fixes the 21 `AgentSyncTests` failures on macOS 27.3.
- **Changed:** a sync refresh no longer reads the whole media index each time, which took
  seconds in a large library.
- Verified with unit tests, real Git, two real engines on one Mac and the installed Mac app
  (evidence). Not yet tried
  between two Macs.

## Unreleased — Encryption declaration (2026-12-23)

- **Changed (build metadata only):** the app's Info.plist declares non-exempt encryption,
  because the iOS app contains Syncthing's TLS and will be offered in France. The French
  declaration and Apple's compliance code are still pending; see
  [`RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md#app-store-connect-encryption-answers).

## Unreleased — No master device (2026-12-22)

- **New (Mac, iPhone, iPad):** devices that joined the same folder sync with each other
  directly, also while the device that shared it is off. Existing folders pick this up by
  themselves after an update: nothing is joined or downloaded again
  ([DEC-0047](../decisions/DEC-0047-members-sync-without-the-source.md),
  evidence). Tested with three real
  engines on one Mac. On the owner's devices the MacBook Air connected directly to the iPhone
  and iPad; a transfer with the source off is not yet tried there.
- **Published:** v0.2.0-beta.2 (build 2), source and unsigned Mac package, as a GitHub
  pre-release. The iOS build 2 was uploaded to App Store Connect for TestFlight on
  2026-12-23, after its App ID and app record were created.

## Unreleased — Folder peer list (2026-12-19)

- **New (Mac, iPhone, iPad):** clicking a folder's peer count ("2 of 3") opens its peer
  list, like Resilio Sync's: every device the folder is shared with, as **N files to**,
  **Synced with**, **Not set up on**, **Paused** or **Offline**, with the connection icon.
  On iPhone and iPad it is the **Peers** row in a folder's ⓘ details. Read on demand from
  the engine's per-device completion; unit-tested (`FolderPeerListTests`), macOS, iOS and
  iOS Simulator builds pass, checked in the installed Mac app. Not yet tried on an iPhone or iPad.

## Unreleased — Public beta export (2026-12-14)

- **New (process, no app code changed):** `scripts/export-public` makes public, one-commit
  copies of Mississipeer and PeerSyncKit without the owner's personal data or test records,
  and refuses to finish if any known identifier is left
  ([DEC-0046](../decisions/DEC-0046-public-beta-on-github.md)). The Mac beta is the
  unsigned Local Test package built from that copy. The procedure is in
  [`RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md#public-beta-on-github).

## Unreleased — Two Macs, iPhone and iPad on one folder (2026-12-10)

- **Verified (no code changed):** one Read & Write folder across the MacBook Pro, the MacBook
  Air, the iPhone and the iPad on home Wi-Fi. Edits, rename, move, delete, a conflict, syncing
  with the Air's app closed, app restarts, sleep in the middle of a 300 MB transfer, uploads and
  edits from the iPhone and iPad, and force relaunches all passed, with matching hashes
  (evidence). Away from home, an unattended reboot, cellular and playback were
  not checked.

## Unreleased — Faxx's identifiers and first project on PeerSyncKit (2026-12-09)

- **Recorded (no Mississipeer code changed):** the owner chose Faxx's signing identifiers
  (DEC-0041, item 9). Faxx's Xcode project, its plan's N8, now builds against the PeerSyncKit
  revision pinned here, and its test checks that Faxx's names share nothing with Mississipeer's.
  Still open: trying the app group and the shared Keychain item in a signed build.

## Unreleased — Filter by Finder tag (2026-12-09)

- **New (Mac, iPhone, iPad):** the folder browser's chip row ends with one chip per
  Finder tag color used in the folder. Choose one or more to list only the files and
  folders that carry them; tags combine with the kind and **Downloaded** chips.

## Unreleased — Download progress, Mac start-up and browser fixes (2026-12-09)

- **Fixed (Mac):** the app no longer stays on **Starting…**. The helper and the app
  counted conflict copies by walking every file of every folder each time; on a large
  folder on a slow USB drive that walk never finished, so the helper's heartbeat stopped.
  Counts are now made in the background at most every 10 minutes
  ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)).
- **Fixed (iPhone, iPad):** much less work while a file downloads: the folder screen no
  longer looks up paths on disk each time it redraws, Folders no longer re-reads its
  settings file on every sync update, and folders are no longer walked on each refresh.
- **New (iPhone, iPad):** a downloading file's row shows a progress bar with percentage,
  size and time left. A **Downloading N files** row at the top of Folders, and of a
  folder, shows what is left and opens a list of every download with its bar.
- **Fixed (iPhone):** **Full Screen** under a video on a large iPhone turned back to the
  folder list; it now turns the video sideways. The full-screen button inside the video
  also turns a landscape video sideways, even with the portrait lock on.
- **Fixed (iPhone, iPad):** the tab bar keeps its background; the filter chips scroll
  only sideways.
- **New:** sort by **Date Created** (iPhone, iPad; a column on the Mac), and Finder color
  tags as dots after a file's name when the file on that device has them (carried to
  iPhone and iPad by DEC-0045, below).

## Unreleased — Finder tags between devices (2026-12-09)

- **New:** Finder color tags set on a Mac follow the file to other Macs and show as dots
  in the iPhone and iPad folder browser, in Send & Receive and Send Only folders. A tag
  change is a metadata update: nothing is downloaded again. Each tagged file gets one new
  version when a Mac first runs this version
  ([DEC-0045](../decisions/DEC-0045-finder-tags-between-devices.md)).
- **Changed (PeerSyncKit):** folder records keep the engine's extended-attribute options
  through a whole-record write, and file records include the attributes a Mac announced.
- **Known limits:** tags set on iPhone/iPad or in a Mac's Receive Only folder stay local;
  an edit from a device that does not send tags clears them on the Macs.

## Unreleased — Private mode leaks (2026-12-04)

- **Fixed (iPhone, iPad):** coming back to the app no longer shows the private folder you
  left open, or a preview or sheet opened from it. You return to the Folders list.
- **Fixed:** private folders no longer appear while the sync engine is stopped or
  starting, which on iPhone and iPad was every return to the app.
- **Fixed (iPhone, iPad):** the app switcher no longer shows private sheets, previews or
  full-screen video; the cover now goes over them.
- **Fixed:** a sync update arriving at the moment of locking could show private folders again.
- **Changed (Mac):** Private also locks when the last window is closed or minimised, and
  after any automatic lock the app returns to the Folders list
  ([DEC-0033](../decisions/DEC-0033-private-mode.md)).

## Unreleased — Color groups (2026-12-04)

- **New:** put a folder in a **color group** from its menu. The Folders list is then
  headed by group, with headings that fold, and can be filtered to one group. On the Mac
  you can also drag a folder onto a heading. **Edit Groups…** renames, recolors, reorders,
  adds and removes groups. Groups change nothing about what syncs
  ([DEC-0042](../decisions/DEC-0042-folder-color-groups.md)).
- **New:** a folder's color follows it to every device it is shared with, in both
  directions, also with a read-only key. Update every device: an older version shows the
  color message as an offered folder
  ([DEC-0043](../decisions/DEC-0043-folder-colors-between-devices.md)).

## Unreleased — PeerSyncKit preparation (2026-12-04)

- **Internal:** the sync coordinator is split into eight files, with no change in behaviour.
  First code step towards the package shared with Faxx
  ([DEC-0041](../decisions/DEC-0041-peersynckit-shared-sync-package.md)).
- **Internal:** the app, helper and `mississipeerctl` now build with the PeerSyncKit package, at
  a pinned revision. `mississipeerctl` is an Xcode target
  instead of a script; its place in the app is the same.
- **Internal:** the engine's REST client and event loop moved to PeerSyncKit, with the same
  requests and timing.
- **Internal (Mac):** the helper's supervisor, which starts, configures, watches and stops the
  engine, moved to PeerSyncKit, with the app's service manager. Mississipeer keeps its own work
  (holds, cable, sharing, manifests) as steps the supervisor runs. A new script,
  `Scripts/test-sync-agent.py`, showed the helper does the same as before, down to the engine's
  configuration (2026-12-05).
- **Internal:** share keys and join proofs are now made and checked by PeerSyncKit, unchanged.
  Keys and proofs from the previous build and this one are accepted by both (2026-12-05).
- **Internal (iPhone, iPad):** the engine inside the app, its private storage and its local key
  moved to PeerSyncKit, unchanged. The Go bridge, the iOS framework build and the Mac engine
  download moved there too; `Scripts/bootstrap-syncthing.sh` runs PeerSyncKit's script, and the
  new `Scripts/build-syncthing-bridge.sh` builds the iOS framework from Syncthing's signed source
  and copies it here (2026-12-05).
- **Internal:** PeerSyncKit now also has the family-only policy for Faxx: no discovery, relays
  or STUN, fixed and incoming-only device addresses, a fixed hub port that is never moved, and a
  read-back that stops an engine that does not hold the policy. Mississipeer still runs the
  relay-and-discovery policy, and its helper does exactly what it did before
  (evidence, 2026-12-08).
- **Internal:** PeerSyncKit has `PeerSyncEngine`, the smaller API Faxx will use: complete device
  and folder lists written without losing other settings, file and connection events, answers
  to "does this device hold this file", and an audit of who is connected. Mississipeer does not
  use it; its requests are unchanged
  (evidence, 2026-12-09).
- **Internal:** PeerSyncKit can let one new device into one temporary folder on a family hub, for
  at most 15 minutes, after the device proves it holds the invite; any other device stays
  refused. Mississipeer does not use it
  (evidence, 2026-12-09).
- **Measured:** what the pinned engine does on the receiving device when a file is deleted,
  replaced or renamed, and when two devices change it while apart, under each folder option
  PeerSyncKit offers. A test in PeerSyncKit pins the results. No policy is chosen yet; the owner
  decides. Mississipeer is unchanged
  (evidence, 2026-12-09).
- **Decided and built:** family folders in PeerSyncKit keep the last 5 old copies of each file on
  the hub, outside the folder, and every conflict copy on every device, also in a folder made by
  joining. Old copies placed inside the folder are refused. PeerSyncKit also has a sample host,
  a check that two apps' names do not collide, and a test of two apps' engines side by side.
  This completes the extraction's source work. Mississipeer is unchanged
  (evidence, 2026-12-09).
- **Verified:** on a folder of generated pictures, the hub keeps exactly the last 5 versions of
  each edited picture and one copy of each deleted one, outside the folder, while both devices
  hold the same pictures. Mississipeer is unchanged
  (evidence, 2026-12-09).
- **Verified (2026-12-08):** the build with steps 2 to 6 runs on the Mac, iPhone and iPad; the
  iPhone received a file byte-identical and applied its deletion. On the devices, four selective
  sync safety tests fail where they pass on the Mac and Simulator; the move did not cause it
  (evidence).
- **Fixed (Local Test package):** the packaging script signs the FFmpeg framework, and the app is
  allowed to load it. Before, the script stopped without making a ZIP
  ([DEC-0009](../decisions/DEC-0009-local-test-not-release.md)).

## Unreleased — Project folders and agent holds (2026-12-04)

- **New (Mac):** a folder that holds code is treated as a **project folder** when you add
  it. Git data, `node_modules`, build caches and similar files are not synced, and
  changes are sent after 2 quiet minutes. **Project Settings…** in the folder's menu
  changes what is skipped ([DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md)).
- **New (Mac):** coding agents can hold a folder while they work. Nothing is sent or
  received until they finish, and the row shows, for example, **Claude Code working**.
  **Sync Now** overrides it. A hold an agent forgets expires after 30 minutes, then sync
  resumes once the files are quiet.
- **New:** `mississipeerctl hold`, `renew`, `release` and `claude-hook`; Project Settings
  can copy the Claude Code hooks or add an `AGENT-SYNC.md` for other agents.
- **Changed:** Media no longer indexes images inside `node_modules` and other generated
  folders. Resume All leaves folders an agent is holding alone.
- **Fixed (tests):** `Scripts/test-real-syncthing.sh` runs the selective-sync suite again;
  it had been skipping it silently.

## Unreleased — Smooth scrolling while downloading, filter chips, full-screen video (2026-11-27)

- **Faster:** starting a download no longer freezes scrolling on iPhone and iPad. The
  Media tab re-sorted the whole library several times on every sync update, even
  while hidden; it now re-sorts only when the library or a filter changes. Folders
  ignore sync updates that change nothing, a swipe no longer redraws the whole
  screen twice, the browser sorts off the main thread, and a swiped row turns
  **Waiting to download** at once
  ([DEC-0039](../decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md)).
  Browsers also reload less often during a large download.
- **New:** a row of filter chips under the search field replaces the filter button
  (iPhone, iPad, Mac). **Downloaded** shows only items on this device and combines
  with a kind (**Audio**, **Video**, …). On iPhone/iPad the top-right button now
  only sorts.
- **New (iPhone/iPad):** **Full Screen** under a video turns it sideways to fill the
  screen, even with portrait orientation lock on. A rotate button switches between
  sideways and upright.

## Unreleased — Folder progress, browser fixes, Mac Devices back button (2026-11-23)

- **New:** a folder's row is its progress bar on Mac, iPhone and iPad. It fills while
  the folder is **Indexing** this device's files or **Downloading**, and a band sweeps
  across it while other devices' lists are arriving (**Receiving file list · N items**;
  the engine knows no total, so no percentage is shown). Download progress counts from
  the start of each run, so one chosen file in a huge folder still fills from 0%
  ([DEC-0038](../decisions/DEC-0038-folder-row-progress-and-browser-coalescing.md)).
- **Fixed (iPhone/iPad):** opening a subfolder that has nothing on the device yet
  showed the shared folder's top-level items, and downloading a file inside it failed
  with "The operation could not finish. Check background sync and try again." On a
  device the container path is reached both as `/var/…` and `/private/var/…`, and
  the two spellings were compared as different folders.
- **Faster:** folder browsers on iPhone, iPad and Mac no longer list again, re-ask
  the engine and re-count every subfolder on each byte that arrives. Reloads wait
  for a burst of changes to settle (1 s), local items show before the remote listing,
  and sorted rows are kept between redraws.
- **Fixed (Mac):** Settings → Manage Trusted Devices now has a back button. Before,
  it replaced Settings with no way out.
- **Changed:** a Mac copy that cannot open the Keychain because it is not team-signed
  now says so instead of showing "Keychain error -34018". The documented verification
  commands build into `.build/DerivedData-verify`, so they no longer replace the app
  Xcode runs with an unsigned copy.
- Verified by macOS and iPhone Simulator unit tests; not tried on a device. See the
  evidence.

## Unreleased — Cable sync with priority (2026-11-23)

- **New:** a Mac and an iPhone or iPad that already share a folder sync over a USB
  cable, with no Wi-Fi or internet. Plug in and open Mississipeer on both; sync starts
  by itself. The Mac helper forwards the phone's sync port through macOS's `usbmuxd`,
  and nothing changes on iOS ([DEC-0037](../decisions/DEC-0037-usb-cable-sync.md)).
- **New:** the cable always wins. Once the helper has verified who is behind a cable,
  that device syncs only over it: a Wi-Fi, hotspot or internet connection is dropped and
  refused until the cable goes, then sync falls back by itself. The same applies to two
  Macs on a Thunderbolt Bridge.
- **New:** a minimal TLS 1.3 identity probe (CryptoKit). It reads and verifies a
  Syncthing peer's Ed25519 or ECDSA certificate through the cable without opening a
  session. Apple's TLS stack cannot, because it does not offer Ed25519.
- **New:** a connection icon (cable, Wi-Fi, or globe for the internet) shows how each
  folder's online devices are reached. It appears beside the peer count on Mac and
  iPhone/iPad, in the Mac status bar, next to the iPhone/iPad device status, and as
  **Connection** in folder details. Trusted devices show **USB cable** or **Thunderbolt
  Bridge** as their transport.
- Verified by unit tests, a forwarder test against a fake `usbmuxd`, and live on a Mac
  and an iPhone: with Personal Hotspot on over the same cable, the hotspot connection was
  dropped and every connection ran through the bridge. Unplugging, iPad and Mac ↔ Mac are
  not yet tried; see the evidence.

## Unreleased — Media format handlers and MKV playback (2026-11-21)

- **New:** MKV, WebM, AVI, MPEG-TS, FLV and MKA files play on Mac, iPhone and iPad when
  their video is H.264 or HEVC, with picture in picture, AirPlay, tracks and resume as
  for any video. The first open copies the file into a format the player accepts
  (**Preparing Video…**); the original is never changed, and only the two most recent
  copies are kept ([DEC-0036](../decisions/DEC-0036-media-format-handlers-and-ffmpeg-repackaging.md)).
- **Changed:** every format is now recognised, indexed, shown and played through one
  format-handler registry (SVG, Apple native, FFmpeg). New formats are added as handlers.
- **New:** `Scripts/build-ffmpeg.sh` builds a minimal, LGPL-only FFmpeg 9.1 from the
  signature-verified official release into `MississipeerFFmpeg.xcframework`. Run it once on
  a fresh checkout. The release validator now requires the framework and its licence.
- Verified by macOS and iPhone Simulator unit tests that repackage real H.264, HEVC and
  FLAC fixtures and decode frames from the result; see the
  evidence. Not tried on a
  device, with large files, or in a signed release.

## Unreleased — iPhone/iPad browser swipes and in-app playback (2026-11-21)

- **New:** in the iPhone/iPad folder browser, swipe left on a download for **Remove
  Download** (only this device's copy goes; it stays on your other devices). Swipe right
  for **Download**, or **Share** and **Quick Look** on a file that is here.
- **Changed:** tapping audio or video in the browser opens Mississipeer's player, with
  your saved position and picture in picture, instead of Quick Look. Leaving the app
  while a video plays starts picture in picture.
- **Changed:** MKV, AVI and similar files show as video or audio, and opening one says
  iPhone and iPad can't play it yet instead of showing a blank preview.
- Verified by iPhone Simulator unit tests and a Simulator check; see the
  evidence. PiP and swipe-to-remove
  not tried on a device.

## Unreleased — Media Grid and Cover Flow (2026-11-21)

- **Fixed:** the Mac could open on "Sync off" with no folders while a library on an
  external drive was being scanned. The start-up media scan now runs in the background;
  folders and sync appear at once (this also affected the previous build).
- **New:** Media has **List**, **Grid** and **Cover Flow** layouts, switched at the top of
  Media; each type remembers its own (Audio opens in Cover Flow, Video and Images in Grid)
  ([DEC-0035](../decisions/DEC-0035-media-grid-and-cover-flow.md)).
- **New:** artwork for files on the device, drawn by QuickLook from the file itself
  (photos, video frames, PDF pages, album art), kept in memory only.
- Verified by unit tests, a rendered grid with real thumbnails, and a Cover Flow geometry
  render; see the evidence.

## Unreleased — Remove All Downloads (2026-11-21)

- **New:** **Remove All Downloads…** on a selective folder (Mac ⋯ menu and browser bar;
  iPhone/iPad ⓘ details, touch-and-hold menu and browser banner), and **Remove Downloads
  Here…** inside a subfolder. Everything downloaded goes back to online only in one step
  ([DEC-0034](../decisions/DEC-0034-remove-all-downloads.md)).
- **Changed:** removing a folder or several items no longer stops at the first file that
  can't go. Open, unsynced or not-yet-shared files are kept and keep syncing; the rest are
  removed, and the message says how many were kept and why.
- Verified by macOS and iPhone Simulator unit tests, including two new fake-daemon
  coordinator tests; see the evidence.
  Not tried in the running app or on devices.

## Unreleased — Private mode (2026-11-21)

- **New:** **Make Private…** on any folder, on Mac, iPhone and iPad. A private folder
  and its media, search results and playlist entries are hidden from Folders and Media
  until you tap the **lock** and use Face ID, Touch ID or your passcode or login
  password. It keeps syncing; other devices are not told
  ([DEC-0033](../decisions/DEC-0033-private-mode.md)).
- **New:** on iPhone and iPad a private folder leaves Mississipeer's folder in the Files
  app, so Files and other apps' file browsers cannot list it. **Remove from Private**
  and **Disconnect** put it back. The move pauses the folder, renames it in one step,
  and is finished or undone at the next launch if interrupted.
- Private locks when you leave the app (iPhone/iPad) or hide the app, lock the screen
  or sleep the Mac; the app-switcher preview is covered.
- Media keeps playback positions when a folder moves; a scan that races a move no
  longer saves a half-empty result.
- Verified by macOS and iPhone Simulator unit tests, including real moves against a
  fake daemon; see the evidence. Not tried in
  the running app, with Face ID or Touch ID, or in the Files app on a device.

## Unreleased — Remove Download and item states (2026-11-19)

- **New:** **Remove Download** on files and folders in a selective folder, on iPhone, iPad
  and Mac: the item goes back to online only here and stays on the other devices. It
  reads **Stop Download** on an item that has not arrived. It works only while the
  device the folder was shared from is connected and has the current version; a file
  with unsynced changes, or one open in the player, is kept with a plain explanation
  ([DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)).
- **New:** every item in the folder browsers shows where it stands: on this device,
  Downloading, Waiting to download, Waiting for a device, or Online only.
- Media keeps a removed file's row and playback position; downloading it again brings
  back the same item.
- An interrupted removal is undone on the next refresh, so no file is left here that
  has stopped syncing.
- Verified by macOS and iOS Simulator unit tests, a fake-daemon coordinator test and a
  pinned-daemon test in Read Only and Read & Write folders; see the
  evidence. Not run in the
  app UI or on physical devices.

## Unreleased — Final app icon (2026-11-19)

- **New:** the Mac, iPhone and iPad app icon is now the owner's branching-network
  logo, replacing the water-waves placeholder. `Scripts/generate-app-icon.swift`
  renders every size from `docs/Icon logo/Mississippeer icon.png`.
- Verified by macOS and iOS Simulator builds; not yet seen in the Dock, Finder or
  on a device Home Screen.

## Unreleased — Selective sync for joined folders, priority, time estimates (2026-11-19)

- **New:** a folder joined by key or QR code starts with selective sync on, on every
  platform: every file is listed, online-only items show a cloud, and nothing downloads
  until chosen. Tap (iPhone, iPad) or double-click (Mac) to download; **Download
  Everything…** turns it off for the folder, one way
  ([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md)).
- **New:** **Prioritize Download** on a file or folder, by touch and hold or right-click.
- **New:** time estimates from the measured download speed on folder rows, in the
  browsers and before Download Everything; the Mac status bar shows the current speed.
- **Fixed:** the icon at the right of the Mac Folders status bar did nothing; it now opens
  **Sync status**.
- **Fixed:** reading the sync engine's `null` replies after clearing ignore patterns or
  prioritising with nothing queued.
- The backup-policy test no longer touches the real Documents folder (still flaky).
- Verified by macOS, iOS Simulator and pinned-daemon tests and an iPhone-to-iPad
  Simulator join; see the evidence.

## Unreleased — Browse folders on the Mac (2026-11-19)

- **New:** clicking a folder in the Mac app's Folders lists its files in place, read-only:
  a clickable path, Name/Date Modified/Size/Kind columns, a kind filter, search,
  **Reveal in Finder** at the top, and ⓘ for details. Double-click opens a subfolder or
  previews a file in Quick Look; right-click adds Open with Default App, Copy Path and
  Share ([DEC-0030 amendment](../decisions/DEC-0030-qr-share-keys-and-ios-folder-browser.md)).
- **Changed:** folder details moved from double-click to the row menu and the browser's ⓘ.
- **Fixed:** document packages such as `.rtfd` open as files in both browsers instead of
  being browsed like folders.
- The iPhone browser was seen running on a Simulator for the first time. Verified by
  macOS and iOS Simulator unit tests and an offscreen Mac render; see the
  evidence.

## Unreleased — Folders laid out as a file list on iPhone and iPad (2026-11-06)

- **Changed:** Folders on iPhone and iPad is a plain list like a file manager: an
  outlined folder icon (a crossed-out pencil for Read Only), the name, **Peers: N** or
  **No peers** with a transfer percentage, and an ⓘ button that opens the folder's
  details and actions.
- **Changed:** Share a Folder, Scan a QR Code and Enter a Key or Link moved from the
  list into the **+** menu at the top right; This Device's sync status moved to the
  top-left button. A line above the list still says when sync is off or starting.
- **New:** in a folder, subfolders show their size and file count and files show
  size and modification time; tapping the title lists the path back to Folders and
  jumps to any level; a top-right menu sorts by name, date or size and filters by
  kind; search filters the current level.
- Verified by macOS unit tests and an iOS Simulator build; see the
  evidence.

## Unreleased — Share keys by QR code; browse folders on iPhone and iPad (2026-11-05)

- **New:** the Share sheet shows the key as a QR code on iPhone, iPad and Mac, and all
  three can scan one when joining a folder
  ([DEC-0030](../decisions/DEC-0030-qr-share-keys-and-ios-folder-browser.md)).
- **New:** tapping a folder on iPhone or iPad lists its files, read-only. Files open in
  Quick Look. The share sheet moved to the browser's toolbar and the row's context menu.
- **Fix:** the macOS app lacked the camera entitlement its Hardened Runtime needs, so
  scanning could not work on a signed build, including for pairing.
- **Fix:** the Mac's share QR code was small; it is now larger, on a white card.
- Physical camera scanning has not been run. See the
  evidence.

## Unreleased — Low-storage folder message (2026-11-05)

- **Fix:** a folder stopped or held back because the device is nearly full read "The
  sync engine cannot read this folder". It now reads "This device is almost out of
  storage. Free some space to keep syncing." The message is fixed text, so no path
  reaches the UI. Syncthing's disk limits are unchanged.
- Verified by unit tests with Syncthing v2.1.2's exact error wordings; not run
  against a real full disk or on a physical device.

## Unreleased — Share folders from iPhone and iPad (2026-11-05)

- **New:** iPhone and iPad can create and share a folder with no Mac: new or copied from
  Files, with a Share sheet for keys, devices, Read & Write, Rotate Keys and Remove
  ([DEC-0029](../decisions/DEC-0029-ios-share-source-and-proof-refresh.md)). Both devices
  must have the app open, and the app says so.
- **Change:** enrollment moved from the Mac helper to `Shared/ShareEnrollmentEngine.swift`.
- **Fix:** joining while the source was away for over 15 minutes hung silently; the
  recipient now refreshes its proof when the source returns.
- **Fix:** an admission interrupted past its proof's expiry blocked the device for good.
- **Change:** folders created on a phone are included in iCloud Backup. Joined folders
  stay excluded.
- Verified on two iOS Simulators; physical devices are pending
  (evidence).

## Unreleased — Pause All, library, peer count and SVG fixes (2026-11-05)

- **Fix (Mac):** Pause All and every pause were undone within seconds, because the
  helper's configuration rewrite dropped each folder's `isPaused`.
- **Fix:** concurrent adds could create duplicate libraries for one folder. Existing
  duplicates are repaired at launch, keeping resume positions and playlist entries.
- **Fix:** "Peers online" counts every device sharing the folder, including those
  that joined by key.
- **New:** read-only SVG viewer on Mac, iPhone and iPad
  ([DEC-0028](../decisions/DEC-0028-svg-read-only-image-mode.md)).
- Verified on two physical Macs; nothing was checked on an iPhone or iPad screen
  (evidence).

## Unreleased — Real-conditions first pass (2026-11-05)

- Two physical Macs passed Read & Write, Read Only, conflict, restart and
  keep-syncing checks on LAN; an iPhone XS Max received live changes and indexed
  its joined folder. No code changed. LOCAL TEST — NOT RELEASE EVIDENCE.
- Found: duplicate library rows on a joining Mac, and "0 of 0" peers on every Mac
  folder row. Phone playback, iPad, relay, sleep, reboot and Revoke remain
  (evidence).

## Unreleased — iOS indexes joined sync folders in Media (2026-10-19)

- **Fix (iOS):** joined share folders were saved as sync folders, but the media
  indexer discarded iOS folder-registration requests. The coordinator could not
  assign a library binding, so synced content never appeared in Media. The
  indexer now binds only sync-registered folders inside
  `Documents/Mississipeer`, scans them locally, and relies on the existing
  sync-completion rescan for files that arrive later. Arbitrary local-folder
  ingestion remains unavailable.
- Verification: macOS ran 188 tests (7 skipped, 0 failed); iPhone 17 Simulator
  ran 147 (1 skipped, 0 failed); iOS device/Simulator builds and strict docs
  verification passed (evidence).
  Physical iPhone acceptance remains pending.

## Unreleased — Real-conditions checklist and plan refresh (2026-10-15)

- New [real-conditions checklist](../roadmap/REAL_CONDITIONS_CHECKLIST.md): one
  physical pass on the Macs, iPhone and iPad that finishes WP1.2 and WP3.7.
- The [daily-driver plan](../roadmap/DAILY_DRIVER_PLAN.md) now records that the
  alpha route moved to join-by-key (DEC-0025) and shows each package's real
  status.
- Local Test package rebuilt from `a6f3c69`, SHA-256 `e8ca3863…92d054`
  (LOCAL TEST — NOT RELEASE EVIDENCE).

## Unreleased — Share sheet names each destination (2026-10-15)

- **Fix (Mac):** the source's Share sheet labelled every enrolled destination
  "Shared Mac". The helper looked the joiner up after it had already left
  Syncthing's pending list. It now uses the name the device announced (pending
  entry, configured name, or provisional record), cleaned to a short label with
  no domain or address, and refreshes it from each new connection. Existing
  "Shared Mac" rows are renamed automatically. Each row also shows Syncthing's
  seven-character short device ID
  ([DEC-0027](../decisions/DEC-0027-share-recipient-labels.md)).
- **Change (iOS):** iPhone and iPad announce themselves to peers as "iPhone" or
  "iPad" instead of `localhost`.
- No signed payload or configuration schema changed.

## Unreleased — iPhone joins by key on hardware (2026-10-15)

- **Fix (Mac and iOS):** share keys shown after the app reloaded its
  configuration failed their own signature ("The source signature on this
  share key is invalid"), because keys were signed with millisecond dates and
  stored as ISO-8601 whole seconds. Keys and join proofs are now signed with
  whole-second dates ([DEC-0026](../decisions/DEC-0026-whole-second-share-timestamps.md));
  verification is unchanged. **Press Rotate Keys once** on each shared folder
  after updating; enrolled devices stay connected.
- **Fix (Mac and iOS):** `joinShare` PUTs the proof-labelled folder to the
  daemon before saving the folder record, so an interleaved refresh can no
  longer replace the join proof with the folder name and strand the join.
- First physical iOS join: an iPhone XS Max joined the source Mac's Read Only
  share on the LAN, and all 19 files (170 MB) were hash-identical to the Mac's.
  macOS 186 tests and iOS Simulator 144 tests, 0 failures
  (evidence).
- Not yet verified: iPad join, Read & Write from the phone, relay/cellular,
  backgrounding and relaunch on the device.

## Unreleased — iOS bridge build reads its signed checksum list again (2026-10-15)

- **Fix (build):** `build-xcframework.sh` failed with "could not read
  authenticated release checksum list". Syncthing signs v2.1.2's
  `sha256sum.txt.asc` with the pinned key and also with its pre-November-2024
  key, which is deliberately not imported; gpg therefore exits non-zero and
  deletes a `--decrypt --output` file. The script now reads the plaintext from
  standard output and requires, from that same gpg run, one plaintext, a
  `VALIDSIG` from the DEC-0003 fingerprint, and no bad, expired, revoked or
  otherwise unverifiable signature. The trust anchor, fingerprint and pinned
  digests are unchanged
  (evidence).

## Unreleased — iPhone/iPad join folders by key (2026-10-15)

- **New (iOS):** Folders now has **Turn On Sync** and **Enter a Key or Link**.
  A validated share key joins the folder into a new directory under
  `Documents/Mississipeer/` (visible in Files, excluded from iCloud Backup);
  the whole folder downloads while the app is open
  ([DEC-0025](../decisions/DEC-0025-ios-join-by-key-managed-storage.md)).
  Folder rows show progress and health, with Pause/Resume, Check for Changes,
  and Disconnect (keeps files). The "Folder sync is managed on Mac" screen and
  its "Available on Mac" alert are gone.
- `joinShare` runs on iOS only for destinations strictly inside the managed
  root (`unmanagedDestination` otherwise). `acceptFolder`, share creation and
  pairing remain Mac-only. No signed format, timing, or rejection path changed.
- **Fix (Mac and iOS):** folder reconciliation no longer treats the local
  device that Syncthing always lists as drift. It re-PUT every folder on each
  refresh (about 500 config saves per second) and replaced a joiner's signed
  join-proof label with the folder name, so shares joined by key never
  enrolled. The proof label is now kept until the source admits the joiner.
- Two-Mac Read Only join, initial transfer and live change verified on
  hardware (evidence).
  Keys issued by the 10-07 build fail signature checks; rotate them.
- Not yet verified: engine start and a real join on a physical iPhone/iPad.

## Unreleased — Agent sync coordination (2026-10-09)

- **New (Mac):** embedded arm64 `mississipeerctl` exposes schema-1 redacted JSON
  status, paged pending transfers, error counts/codes and peer progress. Agents
  can resolve their working path to a managed folder, request explicit
  pause/resume, capture changed files and wait for those exact indexed revisions
  and chosen peer acknowledgements ([DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md)).
- Waits check actual bytes and exact vectors, reject superseded changes and
  temporary/offline/paused peer copies, validate membership/root binding, and
  cancel networking at a monotonic deadline. `revision` plus `--local-only`
  supports incoming-file readiness; checkpoints scan only named regular files
  and indexed deletions. No filesystem lease, mobile control or HTTP/MCP endpoint.
- Pause writes existing intent through the locked configuration store before
  patching/confirming the daemon. Failure may retain intent; observation reports
  requested/actual separately. No new configuration, SQLite or signed format.
- Private bounded versioned tokens use `0700`/`0600`, atomic publication,
  digest/schema/path checks, and are refused inside registered sync roots.
  Local Test and release validators now cover the CLI; iOS forbids embedding it.
- Normalize pinned REST null empty transfer/error lists to empty collections.
  Verify bytes using indexed block counts so retained block sizes after resizing
  do not reject correctly synced content.
  Correct stale wiki test counts, executable-checker instructions, runtime
  ownership notes and environment-variable spellings found in the prior review.
- Commands, results and physical/release limits are in
  the evidence.

## Unreleased — Share sheet for joined folders (2026-10-07)

- **Fix (Mac):** on a Mac that joined a shared folder, the Share sheet showed
  the source's orange "New recipients stopped" badge. Every joined folder is
  stored with `acceptsNewRecipients: false`, so this was always shown. It also
  showed the Read Only enforcement caveat, even to Read & Write members, and
  used a fixed 620 pt height. Members now see a compact **Shared Folder** sheet
  with their access chip, a plain explanation of what it allows, and who
  controls membership. The source view is unchanged.
- No data, format, or behaviour change beyond presentation.
  `ShareFolderPresentationTests` (3) cover the member/source split and render
  the member sheet offscreen in light and dark. The macOS suite ran 157 tests
  (7 opt-in skips, 0 failed). Not clicked through in the running app.

## Unreleased — Mac sync runs whenever the app is open (2026-10-07)

- **Behaviour (Mac):** sync now always runs while Mississipeer is open. It no
  longer needs the background-sync login item or its System Settings approval
  ([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)). The
  app launches its bundled helper as a child (`--app-session-parent <pid>`),
  and the helper stops when the app quits or crashes.
- **Background sync is now an extra:** **Settings → Sync → Keep syncing after
  Mississipeer quits**. Onboarding no longer registers the login item.
  Turning the option off no longer stops the daemon; the app's helper takes
  over while the app is open.
- **Safety:** a new supervisor lock (`Sync/agent.lock`) lets exactly one helper
  own the daemon, and a heartbeat check makes a new helper yield to a running
  pre-DEC-0023 helper. Disabling the login item no longer deletes
  `runtime.json`. The hidden control folder is created at app start.
- **UI:** the "Enable" banner, "Waiting for Background Sync", and the
  "Background Transfers" section are gone. Settings shows the sync engine
  state and the login-item approval prompt only when it applies.
- No configuration-format, signed-payload, Syncthing-pin, or new timing
  constant change. The macOS suite ran 154 tests (7 opt-in skips, 0 failed),
  the iPhone Simulator ran 138 (1 skip, 0 failed), and both iOS builds passed.
  Isolated end-to-end helper handover checks passed. Not run: a signed build on
  a physical Mac, or the real-daemon suite.
  Evidence.

## Unreleased — Resilio-style app shell and Pause All (2026-10-07)

- **UI (Mac first):** the shell is now **Folders**, **Media**, and **Settings**
  under a large **+** at the top of the sidebar. The + panel offers Add a
  Folder, Enter a Key or Link, and Pair a Device, each with a one-line
  explanation. Media holds **Library | Now Playing**, and playing an item opens
  Now Playing. Trusted devices stay in Settings
  ([DEC-0022](../decisions/DEC-0022-resilio-style-app-shell.md)).
- **Folders** is a flat Resilio-style table: filter tabs, toolbar search, and
  Name, Status, and Peers online columns. Hover or selection shows
  Pause/Resume, Share, and a ⋯ menu, with the same actions on right-click and
  details on double-click. The large header, Direction column, card panels,
  and an unused share-key helper are gone.
- **New:** **Pause All / Resume All** in a Folders status bar, with a
  folder-state summary. Pause All pauses each folder individually, so resuming
  one folder afterwards syncs only that folder.
- "Preferences" is now "Settings" and "Add Library" is now "Add a Folder"
  throughout. iPhone/iPad get the new section names and the Media tab, with no
  + panel.
- No engine, helper, configuration, timing, or signed-format change.
  Evidence.

## Unreleased — Local Test package for two-Mac dogfood (2026-10-07)

- **Build only (WP1.1):** a fresh ad-hoc Local Test package was built from
  `9824e18` with clean DerivedData. SHA-256 `9134afce…64c0b`; app, helper,
  and Syncthing v2.1.2 are arm64-only. No source changed. **LOCAL TEST — NOT
  RELEASE EVIDENCE.** Evidence.

## Unreleased — green test baseline (2026-10-07)

- **Fix:** the selective-sync store's `complete` transition wrote a
  nonexistent `intent` column. It now updates only the payload; the schema is
  unchanged.
- **Fix:** becoming running no longer triggers a redundant second snapshot
  refresh when no share operations are queued. This halves the REST refresh
  on each iOS foreground activation.
- **Tests:** the quarantine tests follow the journal's write-ahead quarantine
  name. The fake REST layer no longer blocks URLSession's shared protocol
  thread while it holds a response.
- macOS 143 executed / 7 skipped / 0 failed (was 7 failed); iPhone and iPad
  Simulators 130 / 1 / 0.
  Evidence.

## Unreleased — daily-driver plan (2026-10-07)

- **Docs only:** [`roadmap/DAILY_DRIVER_PLAN.md`](../roadmap/DAILY_DRIVER_PLAN.md)
  orders the remaining work into agent-sized packages that end in a
  whole-folder Mac/iPhone/iPad alpha before selective sync. It records the
  current macOS baseline (143 executed, 7 skipped, 7 failed) and the owner
  decisions needed first. No source changed.

## Unreleased — Faxx shared-sync agreement (2026-10-07)

- **Docs only:** [`roadmap/FAXX_SHARED_SYNC.md`](../roadmap/FAXX_SHARED_SYNC.md) records the
  owner's decision that Faxx will run on Mississipeer's sync engine through a shared
  `PeerSyncKit` package after the V1 sync track, and what that package must provide
  (notably a family-only connectivity mode). No source changed.

## Unreleased — iPhone/iPad review fixes (2026-10-03)

- **Build:** generic iOS Simulator builds failed to link because the bridge
  framework has no x86_64 slice. Simulator builds are now arm64-only. The
  `SyncthingBridge.xcframework` prerequisite is documented. The app target's
  ignored `INFOPLIST_KEY_*` settings are gone. `ShareInfo.plist` now carries
  `MississipeerKeychainGroup` (team-prefix validated by `KeychainAccessGroup`),
  `MississipeerLocalTestBuild`, and multiple-window support.
- **Lifecycle** ([DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)):
  the embedded engine stops on `.background`, not `.inactive`, so Control
  Center, the app switcher, and system prompts no longer restart it. The
  shutdown-lease expiration handler ends its UIKit background task
  synchronously.
- **Storage:** stored folder, library, and media URLs inside an earlier iOS app
  container are rebased on read. iOS Files-app folders keep real bookmarks. The
  database and configuration no longer fall back to the temporary directory.
  iOS rescans a library when its synced folder finishes pulling.
- **Player:** the AVKit controller no longer overwrites Now Playing. The resume
  position is kept when the duration is unknown or stale. The audio session is
  activated on play, not on load, and released when the queue ends. Embedded
  cover art is shown in the player and on the Lock Screen. Synced/downloaded
  files now hold a selective-sync file-use lease while open. The full database is
  no longer reloaded on each selection. A periodic time tick from before an
  explicit seek can no longer overwrite (and checkpoint) the sought position.
- **iPhone/iPad UI:**
  - The music card no longer clips on a compact iPhone.
  - Library rows use only the context menu for video previews.
  - Documents open in full-screen Quick Look and images use a bounded inline
    view.
  - The playlist editor has a searchable media picker and asks before
    discarding changes.
  - The mini-player sits above the tab bar.
  - A full-width iPad uses a sidebar.
  - Duplicate titles are removed.
  - Device-management controls are hidden on iOS (DEC-0020).
  - Container paths are never shown.
  - Copy Redacted Diagnostics works on iOS.
  - iPad pairing envelopes report iPadOS.
- **Selective store:** `PRAGMA journal_mode=WAL` no longer fails the open
  because it returns a row.
- **Tests:** the suite now also runs on an iOS Simulator destination; the
  Mac-only share-queue test skips there.
- Registered the existing DEC-0020 record, whose absence failed the docs gate.
  Evidence.

## Unreleased — selective-sync feasibility (2026-10-02)

- Added typed catalogue, ignore, file-state, need, and priority REST surfaces and
  isolated two-peer probes. Browse includes ignored peer files, but its depth
  limit does not paginate breadth; exact file priority works, while directory
  priority did not reorder descendants in the measured queue.
- Rejected raw unignore after witnessing an empty-version deletion record in
  the source's receiver-specific index. Rejected whole-folder reset after the
  corrected test matched both peer vectors yet lost a newer retained-file edit.
  The evidence separates
  those negative results from the private per-file prototype and production UI.
- The corrected six-test feasibility aggregate passed across all three modes:
  exact per-file local metadata removal preserved retained history and remote
  source data, with re-selection where receiving is allowed. Async bounded
  cleanup confirmed owned child termination before deleting scratch homes;
  acquisition readiness now requires bytes and the completed local index row.
  Durable production eviction, packaging, and controls remain unimplemented.
- Corrected manifest descriptions to match the existing timestamp-first replay
  gate and publication on relevant events or after 60 seconds. No signed format
  or runtime behavior changed.

## Unreleased — isolated iOS engine harness (2026-10-02)

- Authenticated the official Syncthing v2.1.2 source archive with the pinned
  release key and built a private arm64 device/Simulator XCFramework and
  iPhone/iPad harness. [DEC-0018](../decisions/DEC-0018-ios-syncthing-source-and-harness.md)
  records the unsigned-tag clarification and private embedding boundary.
- Ten host tests and the executable iPhone Simulator lifecycle, authenticated
  REST/events, Swift URLSession, unauthenticated rejection, restart/identity and
  stop checks passed. Five corrupted provenance inputs were rejected before
  compilation. Root independently reviewed architecture, linked app metadata,
  and the final-script rejection checks.
- The private loopback integration probe passed on iPhone and iPad Simulators:
  nested files originated from each peer, hashes matched before and after full
  app/Mac process relaunch, device identities stayed stable, and new files
  transferred after restart. Root matched framework, graph, and peer hashes.
  Inherited Go environment/workspace/overlay isolation also passed.
- The evidence keeps these
  checks separate from physical LAN/relay and
  suspension, production wiring, and App Store acceptance.

## Unreleased — shared player implementation (2026-10-02)

- Added device-local mixed playlist storage using targeted SQLite auxiliary
  transactions, preserving media and playback rows. Stable occurrence IDs
  retain repeated entries through editing and native viewer traversal.
- Added audiobook chapters and sleep timer, image slideshow, and native
  Now Playing/remote commands with interruption and route-loss policies.
  [DEC-0019](../decisions/DEC-0019-device-local-playlists-and-media-controls.md)
  records the persistence and control choices; playlist/resume sync remains V2.
- Review added occurrence-preserving playlist shuffle, generation-bound
  interruption handling, visible/idempotent save retry, and immediate clearing
  of stale Now Playing controls on failed loads.
- Checkpoint writes now preserve trigger order, preventing a delayed restored
  position from overwriting a later seek. The registration test also covers a
  symlink alias and compares canonical roots before indexing.
- The final automated pass built Mac and both iOS platforms and passed 97 Mac
  tests, with two opt-in daemon skips and no failures; all 12 focused player
  tests passed.
  the evidence separates these
  checks from acquired-content, physical playback, and distribution acceptance.

## Planning — iPhone and iPad implementation (2026-10-02)

- Added [the iOS implementation plan](../roadmap/IOS_IMPLEMENTATION_PLAN.md):
  verified embedded-engine spike, mobile runtime/shared helper duties, selective
  sync, peer workflows, adaptive iPhone/iPad UI, remaining V1 media, and release
  gates. Current source constraints and future work are kept distinct.
- Linked the plan from the roadmap, current state, and project map. No product
  source, signed format, or accepted decision changed.
- Documentation verification and its limits are recorded in
  the planning evidence.

## Unreleased — synced libraries and player UX (2026-10-02)

- Add Library registers sync intent before ingestion, including while the daemon
  is off. Creating keys stays a separate folder action. No local-only library
  is exposed; disconnect/re-add retains index IDs and playback history.
- Onboarding now leads to adding/joining, has a real retry, and can be rerun from
  Preferences. Add Library remains available after skipping setup.
- Audio/Video/Image/PDF/3D/Document filters use actual file/track types; independent
  availability, search, sorting, continue items, scanning/error/empty actions.
- Real session queue, completion advancement, shuffle, repeat, Next/Previous,
  queue selection, mini-player, and Browse Library navigation.
- Native AVKit video/fullscreen/PiP, AirPlay routing, embedded subtitle/audio
  selection, Quick Look viewers, iOS playback session/audio background mode,
  System/Light/Dark preference, Mac shortcuts, and explicit accessible controls.
- Searchable Sync status columns with compact rows and folder details. Sharing
  controls moved into details; pairing success/copy/camera failures are explicit.
- SQLite v1 upgrades to v2 without deleting history; newer versions are refused.
  [DEC-0017](../decisions/DEC-0017-synced-library-and-native-media.md) records the
  registration/type/schema/native-control choices. Signed peer formats and
  selective-sync policy did not change.
- Automated coverage and native physical limits are recorded in
  the evidence page.

## Unreleased — downloaded media filter and optional video previews (2026-10-01)

### Added

- **Only Show Downloaded Media** in the Library toolbar, independent of search
  and media kind and excluding unavailable/demo items.
- **Video Previews** per library folder, off by default, with automatic local
  thumbnails and nine-frame contact sheets sampled at 10%–90%. Mac uses hover;
  iOS uses long press and still needs physical acceptance with acquired media.
- Actor-owned disposable cache: 160 px maximum edge, 12 KiB per JPEG,
  160 KiB per bundle, 64 MiB total, source-version invalidation, eviction,
  retry and **Clear Video Preview Cache**. Clear/disable reject late generation
  results, and clearing preserves media, opt-ins, and playback data.
- Eleven preview/filter tests, including real AVFoundation extraction from a
  generated video and indexer/resume preservation.
- [DEC-0016](../decisions/DEC-0016-optional-video-previews.md) records the cache
  policy and the V1 requirement to preview online-only videos independently of
  full-video sync selection. That remote catalogue/transport is not built yet.

### Evidence

- `../evidence/2026-10-01-media-filter-and-previews.md`
  records automated checks and physical/online-only limits.

## Unreleased — iOS Xcode warnings (2026-10-01)

### Fixed

- Added an explicit `UILaunchScreen` dictionary to the app's static
  `ShareInfo.plist`; the launch-screen generation build setting was ineffective
  while Info.plist generation was disabled.
- Updated the iOS `RootView` observer to the two-parameter SwiftUI `onChange`
  overload while retaining the macOS 13-compatible observer.

### Evidence

- `../evidence/2026-10-01-ios-xcode-warnings.md`
  records the builds, plist check, and remaining device-acceptance limits.

## Unreleased — macOS folder picker (2026-10-01)

### Fixed

- The **+ → Add Folder** action now presents a folder picker. Add Folder, share
  destination, and pending-folder destination flows use one importer request
  handler instead of competing chained file-importer modifiers.

### Evidence

- `../evidence/2026-10-01-macos-folder-picker.md`
  records the reproduction, automated checks, and the outstanding Golden Gate
  device confirmation.

## Unreleased — V1 re-scope (2026-09-28)

The product target changed from a Mac-only Phase 2 release to V1: Resilio Sync
parity on Mac, iPhone, and iPad, plus a full media player. Documentation only,
apart from one build-script fix.

### Added

- [DEC-0013](../decisions/DEC-0013-v1-resilio-parity-and-player.md): V1 scope.
- [DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md): iOS embeds
  Syncthing as a full peer; replaces the Home Hub gateway plan.
- [DEC-0015](../decisions/DEC-0015-selective-sync-default.md): selective sync
  is the default on every platform, with a no-deletion invariant.
- `AGENTS.md` product-scope section; the Resilio UX reference is now listed in
  the project map.

### Changed

- `wiki/roadmap/ROADMAP.md` rewritten as a V1 checklist with two work tracks
  (sync, player). The former Phases 3–8 are superseded; Phases 0–2 are kept as
  history.
- `AGENTS.md` iOS, player, selective-sync, and Syncthing-pinning rules updated
  to match DEC-0014 and DEC-0015.
- `CURRENT_STATE.md` next actions now start with the owner's Mac dogfood run.
  The open question about shipping an iOS document importer is superseded by
  DEC-0014.
- `.gitignore` excludes the owner's local `test folder/`.

### Fixed

- `Mississipeer/Scripts/build-local-test-zip.sh` used `plutil -insert` for the
  Local Test marker, which aborts under `set -eu` if the key already exists; it
  now uses `plutil -replace`.
- `scripts/verify-docs` lacked its executable bit, so the CI step
  `scripts/verify-docs --strict` would fail with "permission denied".

### Evidence

- `../evidence/2026-09-28-v1-rebaseline-and-local-test-build.md`:
  66 unit tests executed (2 skipped, 0 failures), a clean Local Test package,
  and `scripts/verify-docs --strict` at 52 files, 0 errors, 0 warnings.

## Unreleased — documentation-first handoff

Adopted the documentation-first handoff described in
[`../AGENTS.md`](../../AGENTS.md). No product behaviour changed in this entry.

### Added

- `AGENTS.md`: engineering constraints and the per-session handoff protocol.
- `wiki/`: operational memory — `CURRENT_STATE.md`, `PROJECT_MAP.md` (source map
  and source-to-docs ownership map), `architecture/overview.md`, per-subsystem
  pages, manual pages, roadmap, changelog, decision records, and evidence pages.
- `docs/verification/README.md`: verification workflow and evidence template.
- `docs/verification/fixtures.json`: SHA-256 registry for historical fixtures.
- `scripts/verify-docs`: checks all maintained Markdown links and anchors,
  duplicate/unregistered decision IDs, registry targets, and fixture hashes.
- `.github/workflows/verify-docs.yml`: runs the documentation check in CI.

### Changed

- `PROJECT_STATUS.md`, `Mississipeer/README.md`, `Mississipeer/ROADMAP.md`, and
  `local-test-installation.md` became short pointers into `wiki/`; their content
  moved to the pages listed in `PROJECT_MAP.md` with no claims dropped.
- `RELEASE-RUNBOOK.md` now includes the documentation check in the automated
  gate step.

### Fixed

- The app README pointed at a non-existent `Scripts/local-test-installation.md`;
  the installation guide is now `wiki/manual/local-test-installation.md`.
- The recorded test inventory said "66 unit tests and 2 real-daemon tests"
  (68). The tree contains 64 unit tests plus 2 opt-in real-daemon tests
  (66 methods total); corrected here, in the runbook, and in the manual.
- Several cross-links introduced by the reorganization resolved to the wrong
  directory; the new `scripts/verify-docs` caught them.

### Evidence

- `../evidence/2026-09-25-documentation-audit.md`
  records the audit, the corrected counts, and the discrepancies left for a
  separate change.

## 2026-09-23 — Phase 2 release-gate hardening

Thirteen defects from a line-by-line sync-engine review were fixed, four of them
release-blocking. Full detail in
`../evidence/2026-09-23-sync-engine-review.md`.

### Fixed

- A peer-supplied folder ID could repoint an existing folder, including the
  control folder, and drive a self-sustaining PUT/rescan loop.
- Manifest reconciliation could re-key another device's record from a
  peer-writable file in the shared control folder.
- A daemon restart left the event cursor permanently ahead of the new daemon,
  silently freezing the sync UI for the rest of the session.
- Pausing a folder was silently undone by any mode change, share, or enrollment
  pass.
- A newer configuration schema could be silently replaced by its older backup.
- The helper's config rewrite deleted app-persisted fields such as
  `pendingShareOperationErrors`.
- `SIGTERM`/`SIGINT` did not stop the helper; it relaunched the daemon instead
  of exiting.
- A lost manifest sequence counter locked a device out for days.
- The pinned-version check could not fail: it substring-matched and published
  the pinned constant rather than the measured version.
- Concurrent first-launch identity creation failed the losing process.
- A folder identifier containing `&` or `=` corrupted the helper's status query.
- `configuration.json` was readable beyond its owner despite holding bearer
  capabilities.
- A pasted pairing code could silently evict an already-trusted Mac by naming it
  with a different key.
- The bootstrap replay check compared only the phase and accepted a repeated
  proof nonce while claiming to detect a replay.

### Added

- Real app icon, wired into both platforms, reproducible from
  `Scripts/generate-app-icon.swift`.
- `RELEASE-RUNBOOK.md`, the end-to-end path to a distributed build.
- ARM64-only build for the sync helper so release packaging succeeds.

### Changed

- The pinned-version gate compares the measured version exactly and reports the
  measured value.
- Test scratch directories moved under the repository's gitignored
  `.build/test-scratch/`, overridable with `MISSISSIPPEER_TEST_SCRATCH_ROOT`.
- `test-real-syncthing.sh`, `validate-release.sh`, and
  `validate-ios-archive.sh` regained their executable bit.

## 2026-09-23 — verified-green baseline (`fe2f477`)

Phase 2 source declared green: 66 unit tests, 2 opt-in real-daemon integration
tests, macOS build-for-testing, and iOS device and Simulator builds all
succeeding, as recorded in
`../evidence/2026-09-23-source-gate-run.md`.

### Added

- macOS sync against a pinned Syncthing `v2.1.2` supervised by an
  `SMAppService` login item.
- Folder add/accept/reject, Send Only/Receive Only/Two-Way modes, pause/resume,
  sharing, rescans, and device acceptance/forgetting.
- QR/camera pairing, signed manifests with replay/tamper/staleness rejection,
  media indexing, conflict-copy presentation, and redacted diagnostics.
- Atomic versioned sync configuration with backup recovery and first-launch
  migration from the old sandboxed database.
