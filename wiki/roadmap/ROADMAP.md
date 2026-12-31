# Mississipeer Roadmap

The roadmap is a statement of intent, not a claim about what exists. See
[`../CURRENT_STATE.md`](../CURRENT_STATE.md) for what is implemented today and
[`../systems/`](../systems/) for how the implemented parts work.

## What V1 is

V1 is the release that lets its owner stop using Resilio Sync: Resilio-style
folder sync between Mac, iPhone, and iPad, plus the full media player Resilio
never had ([DEC-0013](../decisions/DEC-0013-v1-resilio-parity-and-player.md)).
Priorities are judged by one question: *can the owner drop Resilio for this?*

UX research on Resilio's flows, terminology, and weak spots is in
`resilio_sync_ui_reference_for_the_sync_nile.md`.

## V1 checklist

Status: ✅ built and tested on Mac · 🟡 partial · ⬜ not started.

### Sync (Resilio parity)

| Feature | Status | Notes |
| --- | --- | --- |
| Folder sync between Macs, LAN and relay | ✅ | Pinned Syncthing; physical multi-Mac check still pending |
| Read-only and read-write keys | ✅ | Signed share invites; read-only maps to `receiveonly` |
| Pair devices by QR or pasted code | ✅ | macOS only today |
| Pause, stop, conflict copies, non-destructive | ✅ | [DEC-0011](../decisions/DEC-0011-non-destructive-sync.md) |
| Sync whenever any other peer is online | 🟡 | Built 2026-12-22 for folders joined by key (DEC-0047) and passed with three real engines; before that only the source connected them. Physical acceptance pending |
| Selective sync by default on every platform | 🟡 | Joined folders start selective ([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md)); Remove Download makes chosen items online only again ([DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)). Any folder can be switched ([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md)); physical acceptance pending |
| Prioritise a folder or file download | 🟡 | Built (DEC-0031); physical acceptance pending |
| Clear per-item state: on device, online only, downloading, waiting for device | 🟡 | Five states in the Mac and iPhone/iPad browsers (DEC-0032); not shown in Media yet; physical acceptance pending |

### Agent coordination

The Mac app now includes a local CLI for agent status, explicit pause/resume and
exact file-revision waits ([DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md)).
See [the caller contract](../manual/agent-sync-cli.md) and
verification evidence. It needs a
running managed engine. Agents can hold a folder while they work, and project folders
skip Git data and generated files
([DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md)). Mobile controls and
HTTP/MCP access remain deferred; a peer index acknowledgement is not application
consumption or a concurrent-editing lock.

### iPhone and iPad as peers ([DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md))

The dependency order, source owners, and iPhone/iPad acceptance gates are in
[the iOS implementation plan](IOS_IMPLEMENTATION_PLAN.md). Implementation is
underway; the status below distinguishes private proof from product behavior.

| Feature | Status | Notes |
| --- | --- | --- |
| Embedded Syncthing, verified source build | 🟡 | Authenticated source and private iPhone/iPad Simulator transfer/relaunch gates passed; production runtime and physical acceptance pending |
| Pair with a Mac (camera QR) and accept folders | 🟡 | Join by share key into managed storage built (DEC-0025); joined folders now bind into Media after registration; device acceptance and pairing pending |
| Share a folder from iPhone or iPad, no Mac needed | 🟡 | Built and passed on two Simulators (DEC-0029); physical acceptance pending. Both apps must be open |
| Browse everything, download on demand, keep offline | 🟡 | Browse, download on demand and Remove Download built (DEC-0031, DEC-0032); Simulator and pinned-daemon tests only |
| Honest foreground/background sync behaviour | ⬜ | No continuous background sync on iOS |

### Player

| Feature | Status | Notes |
| --- | --- | --- |
| Library of folders that contain media | 🟡 | Registered sync folders; iOS indexes joined shares under managed storage; audio/video/images/PDF/3D/documents |
| Only show downloaded media | ✅ | Independent availability selector, combines with search/kind |
| Optional folder thumbnails and 10% video frame previews; clear cache | 🟡 | Local AVFoundation videos implemented; hover/long-press device acceptance pending ([DEC-0016](../decisions/DEC-0016-optional-video-previews.md)) |
| Preview online-only videos before choosing to sync | ⬜ | Required V1 work: peers generate/send tiny images for all enabled-folder videos, independent of full-video selection |
| Classify media by actual file type (UTType) | ✅ | UTType plus audio/video tracks; DEC-0017 |
| Audio and video playback with resume | 🟡 | Mac, AVPlayer; resume is per device |
| Formats AVFoundation cannot play (MKV, VP9, …) | ⬜ | Needs an engine decision |
| Picture in picture | 🟡 | Native AVKit configured; physical acceptance pending |
| Audiobooks: speed, chapters, skip, sleep timer | 🟡 | Shared source/tests built under DEC-0019; acquired-content and physical acceptance pending |
| PDF viewer | 🟡 | Native Quick Look; physical acceptance pending |
| Images and slideshows | 🟡 | Native image preview and lifecycle-aware slideshow; physical acceptance pending |
| USDZ in AR (camera) | 🟡 | Quick Look wired; physical 3D/AR acceptance pending |
| Quick Look fallback for other files (RTF/RTFD, …) and read-only SVG | 🟡 | SVG uses sandboxed WebKit ([DEC-0028](../decisions/DEC-0028-svg-read-only-image-mode.md)), physical acceptance pending. Regular image/text/document files wired; packages skipped |
| Queue and continuous playback | ✅ | Session catalogue queue, shuffle/repeat; automated coverage |
| Playlists mixing media kinds | 🟡 | Device-local SQLite playlists, occurrence-preserving shuffle/viewer traversal; physical and acquired iOS content acceptance pending |
| Dark theme | ✅ | System/Light/Dark preference |

### Quality-of-life candidates

Pick from these as the matching features land. AirPlay/embedded-track menus,
Continue Watching or Listening, Mac shortcuts, and type/search filters are now
implemented; native physical acceptance is pending.

- Now Playing, media keys, Control Center, and lock-screen controls (wired under
  DEC-0019; physical acceptance pending).
- AirPlay; subtitles and audio-track selection.
- Remember speed per item (audiobooks, courses) and "Continue watching".
- Keyboard shortcuts on Mac, with familiar player bindings.
- Per-folder storage view: how much is on this device, "remove local copies".
- A notification when a prioritised download finishes.
- Search and filters by kind across all folders.

## Order of work

The two tracks can run in parallel; within a track the order matters. The
[daily-driver plan](DAILY_DRIVER_PLAN.md) breaks the next steps into
agent-sized work packages that reach a usable Mac/iPhone/iPad alpha before
selective sync.

**Sync track**

1. **Dogfood Mac sync** with the Local Test build on the owner's Macs, using a
   non-sensitive folder alongside Resilio (not on the same folder).
2. **iOS feasibility spike** (DEC-0014 open points).
3. **Selective sync and priority on Mac** (DEC-0015 open points first).
   Include the online-only media catalogue and peer preview transport from
   DEC-0016: enabling folder previews transfers small images for unselected
   videos without fetching/selecting the full movie; cached previews remain
   usable when a peer is offline, otherwise show waiting/unavailable.
4. **iOS peer app**: pairing, accepting folders, selective browsing, offline.

**Player track**

1. Accept the implemented native player/viewers on physical devices: AirPlay,
   PiP, alternate tracks, Quick Look PDF/3D, background audio, and accessibility.
2. Accept the implemented persistent mixed playlists on acquired content.
3. Accept the implemented audiobook chapters/sleep timer and image slideshows.
4. Complete per-kind controls and AR acceptance, and decide a codec engine for
   formats AVFoundation cannot play.

**Release** (Developer ID, notarization, App Store, physical matrix) follows
once the V1 checklist is complete; see
[`../../RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md).

## After V1

- **Faxx shared sync:** extract the sync engine into a `PeerSyncKit` package that Faxx
  (a separate family photo and gazette app) also uses, with a family-only connectivity
  mode. On 2026-12-04 the owner allowed this to start before V1 is done. The design is
  accepted in [DEC-0041](../decisions/DEC-0041-peersynckit-shared-sync-package.md), and the
  package holds the names, the REST client, the event loop, the Mac helper's supervisor, the
  service manager, the signed share formats, the iOS runtime, the Go bridge and the engine
  scripts so far (steps 0 to 6). The checkpoint's automated half passed on real devices on 2026-12-08 (evidence). Step 7 added the family-only policy, fixed addresses and a fixed hub port (evidence); step 8 added `PeerSyncEngine` (evidence); step 9 added temporary admission (evidence); step 10 measured deletions and replacements (evidence); the owner chose versioning on the hub and keeping every conflict copy, and step 11 built it with a sample host and a two-apps test (evidence). The source work is done; the owner's signing comes next. See [FAXX_SHARED_SYNC.md](FAXX_SHARED_SYNC.md).
- **V2:** syncing resume positions between devices (stop on the Mac, continue
  on the iPhone), and syncing playlists. Owner's decision, 2026-09-28.
- Camera backup from iPhone and iPad.
- Archive / version history on iPhone and iPad (built on the Mac, DEC-0056).
- Encrypted folders stored on untrusted peers.
- File Provider placeholders in Finder and Files.
- Other devices; a non-Apple version much later, if ever.

## Settled scope questions

- **Resume across devices:** V2, not V1 (owner, 2026-09-28). V1 resume is per
  device.
- **No Resilio-style "My Devices" linking.** Sharing stays folder by folder:
  linking a device does not automatically give it your whole folder list
  (owner, 2026-09-28).

## History: phases 0–2

The project was built in numbered phases before V1 was defined:

- **Phase 0:** SwiftUI shell, models, mocks, AVPlayer boundary, tests.
- **Phase 1:** local folder media player on macOS: security-scoped folders,
  AVFoundation scanning, SQLite index, FSEvents refresh, playback with resume.
  Embedded artwork caching was deferred.
- **Phase 2:** Syncthing integration on macOS: `SMAppService` helper, pinned
  arm64 Syncthing, typed REST/events, relay connectivity, Sync and Devices
  views, QR/local-discovery trust, signed manifests, migration, packaging
  validation. Its release gate (physical three-Mac matrix, notarized archive)
  remains open; see `Mississipeer/Scripts/phase2-physical-validation-checklist.md`.

The former Phases 3–8 (Home Hub gateway, background downloads, progress and
playlist sync, selective sync UX, File Provider, advanced player) are
superseded by the V1 checklist above and [DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md).
