# Current State

> Last reviewed: 2026-12-31 (Selective sync for any folder; Sync Direction column; Media index launch cost; Dock icon; Group export; Mac app updates; Several folders at once and Git history; Members sync without the source; Folder peer list; Public beta export; Two Macs, iPhone and iPad device pass; Finder tag filter; Finder tags between devices; Download progress, Mac start-up and browser fixes; PeerSyncKit steps 7 to 11; PeerSyncKit device checkpoint; Private mode leaks; Color groups; Project folders and agent holds; Smooth scrolling while downloading, filter chips, full-screen video; Folder progress and browser fixes; USB cable sync; Media format handlers and FFmpeg; Browser swipes and in-app playback; Private mode; Remove All Downloads; Media Grid and Cover Flow)
> Supersedes `PROJECT_STATUS.md`. Detailed history lives in
> [`changelog/CHANGELOG.md`](changelog/CHANGELOG.md) and `evidence/`.

## Snapshot

| Field | Value |
| --- | --- |
| Health | 🟡 Needs attention |
| Target | V1: Resilio Sync parity on Mac, iPhone, iPad, plus a full player ([DEC-0013](decisions/DEC-0013-v1-resilio-parity-and-player.md)) |
| Phase | iOS implementation: production runtime review and selective-sync safety foundation |
| Next milestone | Verify mobile lifecycle ownership, then integrate shared manifest/enrollment duties |
| Blocked | Nothing blocks source work |

On 2026-09-28 the product was re-scoped: V1 is the release that replaces Resilio
Sync, not a Mac-only Phase 2 release. The Mac sync engine and player foundation
are built. iOS sync and selective sync remain V1 work; device-local playlists
and the next player controls have passed their automated source gate. The checklist and order are in
[`roadmap/ROADMAP.md`](roadmap/ROADMAP.md).

## What is true now

- **Selective sync can be turned on for any folder** (2026-12-31,
  [DEC-0060](decisions/DEC-0060-selective-sync-for-any-folder.md),
  evidence). Source only: not installed, not
  released, and the buttons not seen in a running app. **Next (owner):** put this version on two
  devices, then switch a small folder.
- **The Mac folder list shows sizes, sorts, and counts problems** on tabs and group headings
  (2026-12-31, same evidence page). Source only, not seen in a running app.
- **The Mac folder list shows each folder's Sync Direction on this Mac** (2026-12-29,
  evidence). An accepted folder starts Receive
  Only, which looked like a folder that does not sync. **Open:** items this Mac skips still count
  as missing on another device when a third device has them.
- **The Mac app compares two versions of a file, keeps old versions, lists recent changes,
  notifies, and has a menu bar icon** (DEC-0054 to
  [DEC-0059](decisions/DEC-0059-menu-bar-icon.md),
  evidence). Installed on this Mac. **Next
  (owner):** allow notifications when macOS asks, and settle the listed conflicts.
- **The media index is read once per launch, and Folders does not wait for it**
  ([DEC-0053](decisions/DEC-0053-media-index-read-once.md),
  evidence). Measured in the installed Mac app:
  17 s of CPU after launch instead of 440 s. Not tried on an iPhone or iPad.
- **The Mac Dock icon can show the sync state and a speed graph**
  ([DEC-0052](decisions/DEC-0052-dock-icon-status.md),
  evidence). Off by default. macOS only.
- **A color group can be exported to one file and imported on another Mac, iPhone or iPad**
  ([DEC-0051](decisions/DEC-0051-export-a-group-to-a-file.md),
  evidence). Passed with two real engines on one Mac, and
  installed on this Mac, the iPhone and the iPad Pro (team-signed build 3 over build 1).
  **Next (owner):** update the MacBook Air, then import a small group on each device.
- **v0.2.0-beta.6 (build 6) is public and in the live update feed** (2026-12-29,
  [DEC-0050](decisions/DEC-0050-mac-app-updates.md),
  evidence). **Next (owner):** update a Mac that
  has beta 3, 4 or 5 through the app and watch it closely
  ([runbook](../RELEASE-RUNBOOK.md#mac-app-updates)). Team-signed copies on the owner's Macs
  never use this feed.
- **Several folders can be added or accepted at once, and projects carry a copy of their Git
  history** ([DEC-0048](decisions/DEC-0048-several-folders-at-once.md),
  [DEC-0049](decisions/DEC-0049-git-history-copies.md),
  evidence). Passed with real Git and
  two real engines on one Mac. **Next (with the owner, both Macs on the local network):** pair
  the Macs, move one small project from Resilio Sync, then the rest.
- **Devices that joined a folder sync with each other while its source is off**
  ([DEC-0047](decisions/DEC-0047-members-sync-without-the-source.md)): existing folders
  pick it up without joining or downloading again. Passed with three real engines
  (evidence). Installed on both Macs, the iPhone and the iPad, where the
  Air connects directly to both. **Next:** transfer a file with the source Mac off.
- **A folder's peer count opens its peer list** (Mac, iPhone, iPad): each device with
  N files to / Synced with / Not set up on / Paused / Offline. Unit-tested and checked in
  the installed Mac app; not yet tried on the iPhone or iPad.
- **v0.2.0-beta.2 was public on GitHub** on 2026-12-22 (build 2). Build 2 was uploaded to
  App Store Connect on 2026-12-23 and accepted for processing; not yet installed from TestFlight.
  **Next (owner):** file the French encryption declaration and upload it; then add Apple's
  compliance code ([runbook](../RELEASE-RUNBOOK.md#app-store-connect-encryption-answers)).
- **A public beta can be exported** ([DEC-0046](decisions/DEC-0046-public-beta-on-github.md)):
  `scripts/export-public` makes one-commit public copies of Mississipeer and PeerSyncKit with
  the owner's identifiers and test records removed, and the unsigned Local Test package is
  built from that copy. v0.2.0-beta.1 is public (MIT) at github.com/Steolepanda/Mississipeer and
  github.com/Steolepanda/PeerSyncKit. Not yet installed by anyone on a second Mac.
- **Two Macs, an iPhone and an iPad synced one Read & Write folder on real hardware**
  (2026-12-10, evidence): edits, rename, move, delete, conflict, keep-syncing
  with the app closed, restarts, sleep mid-transfer, uploads from the iPhone and iPad, and
  relaunches, with matching hashes. Local Test and Debug builds on home Wi-Fi only. Still open
  for Faxx's gate item 1: away from home through relays, and an unattended reboot.
- **The folder browser filters by Finder tag** (Mac, iPhone, iPad; addendum to
  [DEC-0044](decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)): one chip
  per tag color used at the current level, combined with the other chips. Unit-tested;
  not yet tried on the owner's phone.
- **Finder tags travel between devices** ([DEC-0045](decisions/DEC-0045-finder-tags-between-devices.md)).
  Macs scan and apply the tag attribute in folders that can send; iPhone and iPad copy it
  from the engine's record, because the iOS engine build cannot carry attributes. Verified
  with real engines on loopback and with the iOS engine in the Simulator
  (evidence); not on physical devices.
- **Mac agent coordination is implemented** ([DEC-0024](decisions/DEC-0024-local-agent-sync-coordination.md)).
  The app bundles `mississipeerctl`: redacted JSON folder/transfer/error/peer
  status, explicit pause/resume, checkpoints and `wait-until-synced` for exact
  indexed revisions plus local bytes and chosen peer acknowledgements. It never
  starts an engine. Tokens are private and local; mobile controls are
  deferred; holds came with DEC-0040. See [the manual](manual/agent-sync-cli.md) and
  the verification record.
- **macOS sync is real and runs whenever the app is open
  ([DEC-0023](decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)).** The
  app launches its helper for its own lifetime. The `SMAppService` login item is
  now only the opt-in "Keep syncing after Mississipeer quits". A supervisor lock
  lets one helper own the pinned Syncthing `v2.1.2` daemon. This passed unit
  tests and isolated helper handover checks; it has not been accepted on a
  signed build on a physical Mac. Folders, modes, pause, read-only and read-write
  shares, pairing, signed manifests, conflict presentation, and redacted
  diagnostics are implemented. Accepting a folder offer from a paired Mac downloads
  all of it; folders joined by key start selective (DEC-0031).
- **The app shell is Resilio-style ([DEC-0022](decisions/DEC-0022-resilio-style-app-shell.md)):**
  a large + atop the Mac sidebar, then Folders (flat table, Pause All plus
  per-folder resume), Media (Library | Now Playing), and Settings (with trusted
  devices). Verified by unit tests and offscreen renders; not yet clicked
  through in the running app. `HomeView`/`HomeViewModel` and `DownloadsView`
  remain in source but are unreachable.
- **Libraries are sync-first.** Add Library registers a managed Send Only folder
  before indexing. Disconnected or historical local-only roots are hidden;
  their files/index/resume remain intact and are reused when re-added. Setup
  can be rerun in Settings ([DEC-0017](decisions/DEC-0017-synced-library-and-native-media.md)).
  On iOS, share-key folders under `Documents/Mississipeer` now receive a media
  binding and scan after registration; arbitrary local-folder ingestion remains
  unavailable. Physical iPhone acceptance is pending.
- **Player/UX foundation is implemented.** Type-based Audio/Video/Image/PDF/3D/
  Document filtering, native Quick Look previews, a session queue with real
  shuffle/repeat/advance, mini-player, native AirPlay/PiP wiring, embedded track
  selection, appearance choices, and Mac shortcuts. Native physical acceptance
  is pending. Device-local mixed playlists, chapter navigation, sleep timer,
  slideshow and Now Playing controls passed review and the final source gate.
  Checkpoint writes preserve trigger order, including a delayed restore followed
  by a later seek.
  Cross-device resume and playlist sync are V2.
- **Library filtering and local previews are built.** An independent On This Device
  availability selector combines with search/type. Per-folder video previews default off, use
  nine tiny JPEGs at 10%–90%, and have a bounded clearable cache. Hover/long-press
  acceptance is pending; previewing online-only files still needs a remote
  catalogue and peer transport ([DEC-0016](decisions/DEC-0016-optional-video-previews.md)).
- **iPhone can join a folder by share key, verified on hardware.** Folders →
  Enter a Key or Link joins into `Documents/Mississipeer/<name>`, whole folder,
  while the app is open
  ([DEC-0025](decisions/DEC-0025-ios-join-by-key-managed-storage.md)). On
  2026-10-15 an iPhone XS Max joined a Read Only share on the LAN and received
  19 hash-identical files. Two blocking defects were fixed first: reloaded keys
  failed their signature ([DEC-0026](decisions/DEC-0026-whole-second-share-timestamps.md);
  rotate keys once after updating), and a join could lose its proof label.
  iPad, Read & Write from the phone, relay and backgrounding are unverified.
  Pairing and selective sync are still Mac-only or unbuilt.
- **iPhone and iPad can share a folder, verified on Simulators only.** Folders →
  Share a Folder creates and shares a folder with no Mac; enrollment runs on the
  device while the app is open ([DEC-0029](decisions/DEC-0029-ios-share-source-and-proof-refresh.md),
  evidence). Both devices must have the
  app open. Physical iPhone and iPad acceptance is pending.
- **Share keys travel by QR code, and iPhone and iPad browse folders read-only**
  ([DEC-0030](decisions/DEC-0030-qr-share-keys-and-ios-folder-browser.md),
  evidence). The owner reported
  on 2026-11-19 that QR sharing works on their devices; that report has no evidence
  page yet.
- **iPhone and iPad Folders is laid out as a file list** (2026-11-06,
  evidence): add actions under **+**,
  device status top left, ⓘ details per folder, and a folder browser with sizes, a
  path menu on the title, sort/filter and search. Seen running on a Simulator on
  2026-11-19; not yet checked on a physical device.
- **Joined folders start selective** (2026-11-19,
  [DEC-0031](decisions/DEC-0031-add-only-selective-sync-and-priority.md),
  evidence): folders joined
  by key or QR code list every file and download only what is chosen; **Prioritize
  Download** and time estimates are built. Verified by tests and an iPhone→iPad
  Simulator join; not on physical devices.
- **Remove Download and per-item states** (2026-11-19,
  [DEC-0032](decisions/DEC-0032-online-only-again-and-item-states.md),
  evidence): chosen items can
  be made online only again, only while the share source is connected and holds the
  current version, and only after the engine records the file as ignored. Media keeps
  the row and playback position. Browsers show downloading, waiting to download,
  waiting for a device, online only. Verified by unit, fake-daemon and pinned-daemon
  tests in both joined-folder modes; not clicked through in the app or run on devices.
  Turning selective back on after Download Everything is still unbuilt.
- **Media Grid and Cover Flow** (2026-11-21, [DEC-0035](decisions/DEC-0035-media-grid-and-cover-flow.md),
  evidence): List, Grid and Cover Flow
  layouts with in-memory QuickLook artwork; each type remembers its layout.
- **Remove All Downloads** (2026-11-21, [DEC-0034](decisions/DEC-0034-remove-all-downloads.md),
  evidence): one action frees a selective
  folder or subfolder; files that can't go are kept and keep syncing, the rest are
  removed. Verified by unit and fake-daemon tests; not tried in the app or on devices.
- **Media format handlers and MKV playback** (2026-11-21,
  [DEC-0036](decisions/DEC-0036-media-format-handlers-and-ffmpeg-repackaging.md),
  evidence): one registry
  decides how every format is indexed, shown and played. MKV, WebM, AVI, MPEG-TS, FLV
  and MKA with H.264/HEVC video play in the normal player after a one-time copy by a
  pinned, signature-verified, LGPL-only FFmpeg 9.1. Verified by macOS and iPhone
  Simulator tests that decode repackaged frames; not tried on a device or with large files.
- **Browser swipes and in-app playback on iPhone/iPad** (2026-11-21,
  evidence): swipe left removes a
  download, swipe right downloads, shares or previews; audio/video opened from Folders play
  in the app's player with picture in picture instead of Quick Look. Verified by Simulator
  tests and a Simulator check; PiP and swipe-to-remove not tried on a device.
- **Private mode** (2026-11-21, [DEC-0033](decisions/DEC-0033-private-mode.md),
  evidence): any folder can be made private. It
  is hidden from Folders and Media until unlocked with Face ID, Touch ID or the device
  passcode or login password, and locks again when the app leaves the foreground (iPhone/iPad)
  or the Mac hides, sleeps or locks. On iPhone and iPad its files move out of the
  Files app. It hides; it does not encrypt. On 2026-12-04 five leaks were fixed, among them a private
  folder that was still open on returning to the app
  (evidence). Verified by macOS and iPhone Simulator unit tests; not
  tried in the running app, with biometrics, or in the Files app on a device.
- **Cable sync with priority** (2026-11-23,
  [DEC-0037](decisions/DEC-0037-usb-cable-sync.md),
  evidence): the Mac helper forwards each
  cabled iPhone/iPad through `usbmuxd`. A TLS 1.3 probe verifies who is behind it, and
  that device is then limited to the cable network, so the cable beats Wi-Fi, a hotspot
  and the internet until it goes. A cable/Wi-Fi/globe icon shows how each folder's
  peers are reached. Verified live with the owner's iPhone, with Personal Hotspot on
  over the same cable; the Mac icon was seen in the running app. Unplugging, iPad and Mac ↔ Mac over Thunderbolt Bridge
  are untried; iPhone ↔ iPad by cable is impossible on iOS.
- **Folder rows are progress bars; browsers fixed** (2026-11-23,
  [DEC-0038](decisions/DEC-0038-folder-row-progress-and-browser-coalescing.md),
  evidence): rows fill while
  indexing or downloading, and sweep while other devices' file lists arrive (count
  only, no total exists). On iPhone/iPad a subfolder not yet on the device no longer
  shows the root's items, and downloading inside it no longer fails. Browsers coalesce
  reloads. Mac Settings → Manage Trusted Devices has a back button. Verified by unit
  tests; not tried on a device or with a large join.
- **Download progress; Mac start-up; browser fixes** (2026-12-09,
  [DEC-0044](decisions/DEC-0044-download-progress-and-off-path-folder-walks.md),
  evidence): the Mac app no
  longer stays on **Starting…** with a large folder on a slow USB drive (conflict counts
  are background walks now, in app and helper). On iPhone/iPad a downloading row shows
  its bar and time left, a summary row lists every download, the browser no longer reads
  the disk while drawing, Full Screen works on a large iPhone and from the player's own
  button, the tab bar keeps its background, chips scroll only sideways, Date Created sorts,
  and Finder tags show where the file has them (they reach iPhone/iPad under DEC-0045). Verified by tests and on the owner's Mac; not yet on
  a phone.
- **Smooth scrolling while downloading; filter chips; full-screen video** (2026-11-27,
  [DEC-0039](decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md),
  evidence): sync
  updates no longer re-sort the Media library or redraw unchanged views, and the
  iPhone/iPad browser sorts off the main thread. Browsers have filter chips with a
  **Downloaded** toggle. On iPhone/iPad, **Full Screen** turns a video sideways, with a
  rotate button. Verified by tests and a Simulator check; scrolling during a real
  download on a device is not yet tried.
- **Color groups in Folders** (2026-12-04,
  [DEC-0042](decisions/DEC-0042-folder-color-groups.md),
  evidence): folders are organised under
  named colors with folding headings, a group filter and an editor, on Mac, iPhone and
  iPad. A folder's color follows it to the devices it is shared with
  ([DEC-0043](decisions/DEC-0043-folder-colors-between-devices.md),
  evidence); verified between two
  real engines on one Mac, not yet between physical devices. Every device needs this
  version. Not yet clicked through in the running app.
- **Project folders and agent holds (Mac)** (2026-12-04,
  [DEC-0040](decisions/DEC-0040-project-folders-and-agent-holds.md),
  evidence): folders that hold
  code skip Git data and generated files and wait for 2 quiet minutes. Agents hold a
  folder with `mississipeerctl` or Claude Code hooks; unrenewed holds expire after 30
  minutes. Verified by unit tests and two pinned engines on loopback; not tried in the
  running app, with a live Claude Code session, or between devices.
- **The Mac browses folders too** (2026-11-19,
  evidence): clicking a Folders row lists
  its files in place, read-only, with Reveal in Finder at the top. Verified by tests and
  an offscreen render; not yet clicked through in the running app.
- **Embedded engine history.** The isolated
  `EmbeddedSyncthingHarness` (in PeerSyncKit since 2026-12-05) passed authenticated-source builds, ten host
  tests, and Simulator lifecycle/REST/events/URLSession/restart checks
  ([DEC-0018](decisions/DEC-0018-ios-syncthing-source-and-harness.md)). Both
  linked app variants are arm64 with iOS 17 minimum and iPhone/iPad support.
  Both iPhone and iPad Simulators exchanged nested files with a disposable Mac
  peer, retained matching bytes and identities through full process relaunch,
  and exchanged new files afterward. This proves loopback transfer and folder
  readiness after restart; physical networking and production pairing/sync
  controls remain unimplemented.
- **Player source gate:** 97 passed, 2 opt-in daemon tests skipped, 0 failed;
  12 focused player tests and iOS device and Simulator builds passed. Physical
  playback remains pending.

## Verification snapshot

2026-11-05 fixes and second pass (evidence):
LOCAL TEST — NOT RELEASE EVIDENCE. Fixed Pause All, duplicate libraries and peer
counts, and added a read-only SVG viewer ([DEC-0028](decisions/DEC-0028-svg-read-only-image-mode.md)).
macOS ran 196 tests (7 skipped, 0 failed); iPhone 17 Simulator ran 153 (1 skipped,
0 failed). Pause All, the repair, peer counts, SVG, Rotate Keys and Revoke passed on
the physical Macs. Not run: anything on an iPhone or iPad screen, relay, sleep or reboot.

2026-11-05 real-conditions first pass (evidence):
LOCAL TEST — NOT RELEASE EVIDENCE. Read & Write edits, rename, delete, Read Only
isolation, conflicts, app restart and keep-syncing passed between two physical
Macs on one Wi-Fi. An iPhone XS Max received live changes, matched 19 of 19 files
and indexed 15 media items. Not run: phone screen or playback, iPad join, relay,
sleep, reboot.

2026-10-19 iOS joined-folder media indexing (evidence):
the iOS Simulator verifies that a registered folder under managed storage
gets indexed while a registered path outside it is refused. macOS ran 188 tests
(7 skipped, 0 failed); iPhone 17 Simulator ran 147 (1 skipped, 0 failed); iOS
device and Simulator builds plus strict docs verification passed, and the app
installed and launched on an iPhone XS Max. Not run: a transfer, Media check or
playback on that phone, or iPad acceptance.

2026-10-15 share recipient labels (evidence):
the source's Share sheet now names each destination from its announced
Syncthing name plus a short device ID, repairs old "Shared Mac" rows, and
iPhones/iPads announce "iPhone"/"iPad" ([DEC-0027](decisions/DEC-0027-share-recipient-labels.md)).
macOS ran 188 tests (7 opt-in skips, 0 failed); the iPhone 17 Simulator ran 146
(1 skip, 0 failed); iOS builds passed. Not run: the rebuilt helper on the
source Mac, or a physical iPhone reconnecting.

2026-10-15 iPhone join by key (evidence):
macOS ran 186 tests (7 opt-in skips, 0 failed); the iPhone 17 Simulator ran 144
(1 skip, 0 failed) on the rebuilt framework. The Simulator and an iPhone XS Max
each joined the source Mac's Read Only share, and all 19 files were
hash-identical. LOCAL TEST — NOT RELEASE EVIDENCE. Not run: iPad, Read &
Write, relay/cellular, backgrounding.

2026-10-15 iOS bridge rebuild (evidence):
`build-xcframework.sh` again completes. Upstream dual-signs the checksum list,
and gpg deleted the `--output` file because the old key's signature cannot be
checked. The script now reads stdout and checks that same run's status. The
trust anchor and pins are unchanged. The rebuilt `SyncthingBridge.xcframework`
replaced the 2026-10-03 stop-gap; iOS device and Simulator builds passed. Not
run: tests or a device install on the new framework.

2026-10-09 local agent sync CLI (evidence):
macOS ran 180 tests (7 opt-in skips, 0 failed), including 23 agent tests; iOS
device and Simulator builds passed. The Xcode-embedded CLI passed 21 disposable
two-peer checks for exact receipt, bytes, pause/resume, deletion and restart.
The separate ad-hoc Local Test package built and verified with an arm64 CLI.
Not run: physical LAN/relay, installed/signed CLI acceptance, release authority
or mobile agent controls. Existing Resilio delivery for this checkout is unknown.

2026-10-07 Mac sync while the app is open (evidence):
macOS ran 154 tests (7 opt-in skips, 0 failed); the iPhone 17 Pro Simulator ran
138 (1 skip, 0 failed); iOS device and Simulator builds passed. The built helper
passed 9/9 isolated handover checks and 3/3 legacy-helper checks in a scratch
home. Not run: a signed build on a physical Mac, or the real-daemon suite.

2026-10-07 green test baseline (evidence):
the 7 long-standing failures are fixed. Two were code bugs: a nonexistent
selective-store column, and a redundant refresh on each activation. Two were
test defects. macOS ran 143 tests (7 opt-in skips, 0 failed); iPhone and iPad
Simulators each ran 130 (1 skip, 0 failed); the iOS device build passed.
Not run: the real-daemon suite or any physical device.

2026-10-03 iPhone/iPad review fixes (evidence,
[DEC-0021](decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)):
the generic iOS Simulator build had been failing on an x86_64 link and now
passes. iOS device and macOS builds pass with no Swift warnings. The unit suite
ran on an iOS Simulator for the first time: 130 executed, 1 skipped, and 7
failed. macOS executed 143, with 7 skipped and the same 7 failures. All 7
pre-existed: two embedded-coordinator event-loop tests and five unfinished
selective-sync store/quarantine tests. No physical device or visual Simulator
check was run.

The embedded-engine evidence
records the isolated source/build/host/Simulator gate, including five corrupted
input rejections. The private transfer manifest records iPhone and iPad passes;
its framework, resolved-graph, and Mac peer hashes were independently matched.
Physical LAN/relay, suspension and distribution checks remain
separate and pending.

The selective-sync feasibility evidence
records private catalogue/priority and pause probes, a received raw-unignore
deletion record, and the corrected whole-folder-reset negative test. Both exact
peer rows matched the opposite local vector after representation normalization,
but a newer retained-file edit was lost in the measured settled state. The
private per-file candidate passed the corrected six-test aggregate across all
three folder modes, retaining file history and source data. Cleanup confirmed
owned-process termination, and acquisition readiness required both bytes and
a completed local index record. Production journaling, file safety, metadata
helper packaging, and eviction controls remain work.

The shared-player implementation and review corrections are recorded in
its evidence page. It covers local
playlist persistence and mixed traversal plus portable player policies, not
physical playback, acquisition, or release acceptance.

2026-10-02 synced-library/player UX (`a4edcac` plus working tree): 85 unit tests
passed, 2 opt-in daemon tests skipped in the full suite and passed in the
separate integration run; Mac build/test and iOS device/Simulator builds
passed. Native Library layouts were rendered at 980 and 540 points.
Commands, documentation-gate results, and physical acceptance limits are in
the evidence page.

2026-10-01 preview/filter work (`a4edcac` plus working tree; macOS 26.5.1,
Xcode 26.5): 75 unit tests passed, 2 opt-in daemon tests skipped. The full suite
ran from an identical temporary source copy because the test app stalled on
external-volume file access. Mac, iOS device and Simulator builds and the docs
gate are recorded in
`evidence/2026-10-01-media-filter-and-previews.md`.
No physical hover/long-press, multi-peer preview, or release-authority checks.

2026-09-28 (`d5eaa7c` plus working tree; macOS 15.7.7, Xcode 26.3):

| Check | Result |
| --- | --- |
| macOS unit tests | 66 executed, 2 skipped (opt-in daemon suite), 0 failures |
| Local Test package, clean build | Built and verified; SHA-256 `9e506a8b…1dcd0` |

See `evidence/2026-09-28-v1-rebaseline-and-local-test-build.md`.
An earlier full gate (iOS builds, real-daemon suite) is from 2026-09-23:
`evidence/2026-09-23-source-gate-run.md`.

Not run in that 2026-09-28 pass: the real-daemon suite, iOS builds, any physical multi-Mac scenario,
notarization, stapling, Gatekeeper, or the iOS archive.

The macOS Add Folder picker regression was reproduced in the connected app on
2026-10-01. Add, join, and accept flows now share one folder importer. The iOS
app's static Info.plist now has a launch-screen configuration, and `RootView`
uses the current two-parameter `onChange` API on iOS. The macOS suite passed
(64 passed, 2 skipped), iOS device and Simulator builds passed, and the strict
docs gate passed. The folder picker still needs confirmation on the owner's
Golden Gate Mac; no physical iPhone or iPad acceptance check was run.

## Next actions

The [daily-driver plan](roadmap/DAILY_DRIVER_PLAN.md) orders the items below
into work packages for delegated agents, and lists the owner decisions
(D1–D7) needed first.

1. **Owner runs the [real-conditions checklist](roadmap/REAL_CONDITIONS_CHECKLIST.md)**
   on the Macs, iPhone and iPad. It finishes WP1.2 and WP3.7. Use the package
   `Mississipeer/.build/Mississipeer-ThreeMac-Test.zip`, rebuilt first: the 2026-11-05
   build (SHA-256 `4006319c…ee0916`) predates QR sharing. Use test folders only, never a
   Resilio folder. Record results as **LOCAL TEST — NOT RELEASE EVIDENCE**.
   Each failure becomes its own fix session.
2. **Production mobile runtime under review:** the authenticated v2.1.2 in-process
   harness passed private bidirectional iPhone/iPad Simulator↔Mac transfer and
   process-relaunch checks. Verify the actor-owned foreground lifecycle,
   authenticated production facade, scene/event cancellation, and storage
   protection, then integrate shared manifest/enrollment duties
   (DEC-0014 open points, provenance clarified by DEC-0018).
   The [iPhone/iPad implementation plan](roadmap/IOS_IMPLEMENTATION_PLAN.md)
   defines the source-provenance, LAN/relay, lifecycle, and subsequent V1 gates.
3. **Selective sync next:** Remove Download is built (DEC-0032). Accept it on a phone
   and a Mac with a real share, then: turn selective back on for folders that
   download everything, show item states and online-only items in Media with
   fetch-to-play, and add peer-generated previews for unselected videos without
   fetching full movies (DEC-0016).
4. **Finish cable acceptance:** unplug during sync and confirm Wi-Fi takes over; then an
   iPad, Wi-Fi fully off, and Mac ↔ Mac over Thunderbolt Bridge (DEC-0037).
5. **Accept the new player/UX on physical devices:** AirPlay/PiP, alternate
   tracks, Quick Look 3D, compact layout, camera failure states, VoiceOver, and
   background audio; accept the persistent mixed playlists and new per-kind
   controls with acquired iOS content.

## Blockers and open decisions

- **PeerSyncKit for Faxx:** [DEC-0041](decisions/DEC-0041-peersynckit-shared-sync-package.md)
  is accepted. Step 0 ran: the engine works inside App Sandbox
  (evidence). Step 1 split the
  coordinator into files without changing behaviour
  (evidence). Step 2 created the
  package next to this repository, pinned by `PeerSyncKit.revision`
  (evidence). Step 3 moved
  the REST client and the event source into it
  (evidence). Step 4 moved the Mac helper's
  supervisor and the service manager; a recorded run shows the helper does exactly what it did
  before (evidence). Step 5 moved the signed share
  formats; old and new builds accept each other's keys and proofs
  (evidence). Step 6 moved the iOS runtime, the
  Go bridge and the engine scripts; the iOS framework was rebuilt from verified source with the
  moved pipeline (evidence). Steps 2 to 6 are
  committed (`4433ddb`). The automated half of the checkpoint ran on 2026-12-08: the new build
  runs on this Mac, connects with the iPhone and iPad, and the iPhone received a file
  byte-identical and applied its deletion
  (evidence). The owner then said go and
  chose to do steps 7 and 8 before the signing questions. Step 7 added the family-only policy,
  fixed and incoming-only addresses and a fixed hub port, on the Mac helper and the iOS bridge;
  Mississipeer's helper trace is identical
  (evidence). Step 8 added `PeerSyncEngine`, the
  API Faxx will use: device and folder lists that keep unknown settings, events, delivery answers
  and an audit, tested with two family engines on loopback
  (evidence). Step 9 added temporary admission of
  one new device to one folder: a stranger is refused while it is open, and its 15-minute
  deadline holds on a pass and across a restart
  (evidence). Step 10 measured deletions,
  replacements, renames and conflicts under each folder option, without choosing a policy
  (evidence). The owner then chose: the hub keeps
  the last 5 old copies of each file outside the folder, and every device keeps every conflict
  copy. Step 11 built that into PeerSyncKit, added a sample host, a name-collision check and a
  test of two apps' engines side by side
  (evidence). A folder of generated pictures
  confirmed the hub keeps exactly the last 5 versions of each, outside the folder
  (evidence). The helper runs as a login item
  and Faxx is tested through TestFlight (owner, 2026-12-09). Mississipeer uses none of it.
  **The extraction's source work is done; the revision for Faxx is the one pinned here.** The
  owner then chose Faxx's identifiers (DEC-0041, item 9), and Faxx's Xcode project (its N8) pins
  the same revision. Next: try the app group and the shared Keychain item in a signed build, then
  Faxx's own N6 work and the owner's device checks.
- No source work is blocked.
- The Local Test package builds again, but a package made since the fix has not been opened yet
  (evidence).
- A distributed build still needs a Developer ID certificate and a `notarytool`
  profile; this machine has neither. This matters only at release.
- Scope questions settled on 2026-09-28 are recorded in the
  [roadmap](roadmap/ROADMAP.md#settled-scope-questions). Cross-device resume is
  V2, and sharing stays folder by folder.
- An iPhone and iPads are available for physical checks. Device LAN/relay,
  suspension, playback, and accessibility gates are still pending. Distribution
  signing and App Store Connect access are later gates.
- Media formats: on 2026-11-21 the owner chose a format-handler registry with FFmpeg
  repackaging over VLCKit (DEC-0036). Older codecs (VP9, WMV, DivX) need a decoding
  handler; whether to build one is open.

## Known problems and risks

- **A revoked device is not told:** it keeps showing the folder as connected
  (evidence).
- **Deleted files have no recoverable copy on other devices.** Resilio's Archive
  keeps one; version history is planned after V1.
- **Selective sync safety may fail on real iPhones and iPads.** Four
  `SelectiveSyncFoundationTests` fail with `fileOperationFailed` on both devices and pass on the
  Mac and Simulator. `SelectiveCacheFileSafety` opens every folder from `/` down, which the iOS
  sandbox likely refuses above the app's container. It fails safe (nothing is deleted), but
  removing a downloaded copy may not work on hardware. Not yet confirmed in the app
  (evidence).
- **Six unit tests cannot pass on a physical device:** five read fixtures by their path on the
  Mac and one writes to `/tmp`. `MississipeerTests` also has no development team set, so a
  device run needs `DEVELOPMENT_TEAM` on the command line.
- **A fresh checkout cannot build iOS** until `Scripts/build-syncthing-bridge.sh` builds the
  gitignored `SyncthingBridge.xcframework` with PeerSyncKit's pipeline.
- **Residual manifest first-claim window.** A device admitted by local discovery
  has no out-of-band key binding, so the first signed manifest naming its
  Syncthing device ID pins its key. See
  [`decisions/DEC-0010-pairing-eviction-and-first-claim.md`](decisions/DEC-0010-pairing-eviction-and-first-claim.md).
- **The pairing identity claim is closed, not authenticated.** A new code's
  installation ID is unverified, which is inherent to a bare pasted code.
- **Remove Download trusts only the share source.** The engine's holder list also
  names devices that keep a file online only, so a file whose only full copy is on
  another recipient cannot be removed. A hand-edited `.stignore` on the source could
  still make the source look like a holder; Mississipeer never writes patterns on a
  source folder. Choosing a removed file again in a Read & Write folder sends the
  engine's empty-version deletion record, which cannot win (DEC-0032). A whole-folder
  reset remains unsafe and unused.
- **Online-only Media rows can outlive the file.** If a file made online only is
  later deleted on every other device, its row stays listed as not on this device
  until the folder is removed.
- **Formats no handler plays yet** (VP9, WMV, DivX/Xvid video; Ogg/Opus/WMA audio)
  are not indexed. MKV and similar with H.264/HEVC play through FFmpeg repackaging
  (DEC-0036), which needs free space equal to the file for its one-time copy.
- **Unsigned verification builds broke the running Mac app.** Building with
  `CODE_SIGNING_ALLOWED=NO` into Xcode's DerivedData replaced the team-signed app; the
  ad-hoc copy hits Keychain `-34018` and sync stops. The documented commands now use
  `-derivedDataPath ../.build/DerivedData-verify`.
- **Every coordinator refresh reloads the whole media library from SQLite**
  (`LocalMediaLibraryIndexer.currentState()`); with a large library this is a large part
  of each refresh (seen on the owner's Mac, 2026-12-09). Not changed by DEC-0044.
- **`testBackupPolicyExcludesJoinedFoldersAndKeepsPhoneOriginatedOnes` is
  order-dependent:** it failed once in the full macOS suite on 2026-11-23 and passed
  when run alone.
- **Environment-variable spelling is inconsistent** (triple-`P`
  `MISSISSIPPEER_TEST_SCRATCH_ROOT` vs double-`P` `MISSISSIPEER_*`).
- **Stale 2026-07-30 `Mississipeer-ThreeMac-Test.zip` and `Mississipeer.app`**
  sit at the repository root (gitignored). They predate the Phase 2 fixes; do
  not test with them.
- **The helper mirrors `ManagedSyncFolderRecord` as `AgentFolder`.** Unmodelled
  keys are preserved on rewrite, but the duplicated model remains a hazard.

## Read next

- V1 checklist and order: [`roadmap/ROADMAP.md`](roadmap/ROADMAP.md)
- Source map and change checklist: [`PROJECT_MAP.md`](PROJECT_MAP.md)
- Architecture: [`architecture/overview.md`](architecture/overview.md)
- Release procedure: [`../RELEASE-RUNBOOK.md`](../RELEASE-RUNBOOK.md)
