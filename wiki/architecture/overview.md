# Architecture Overview

> Last reviewed: 2026-12-05 (harness moved to PeerSyncKit; agent holds; USB cable sync)

Mississipeer is a Resilio-style folder sync tool for Mac, iPhone, and iPad with a
full media player built in ([DEC-0013](../decisions/DEC-0013-v1-resilio-parity-and-player.md)).
Today the sync half runs on macOS around a bundled Syncthing daemon. The media
half browses only registered sync folders; its session queue and native viewers
are implemented, and per-device playlists are persisted beside media history.
This page describes the current topology; the planned iOS peer is noted where
it will change it.

## Process topology

Three processes matter:

```text
Mississipeer.app (SwiftUI, macOS + iOS)
  AppContainer  ── one SyncthingCoordinator actor shared as
                  SyncEngineProtocol + SyncthingControlling + DeviceManaging
      │
      │ writes Sync/configuration.json (atomic, flock, 0600)
      │ reads  Sync/runtime.json + Sync/heartbeat.json
      │ reads  Sync/Control/manifests/*.json
      ▼
MississipeerSyncAgent.app (no UI; app-session child and/or login item)
  SyncthingSupervisor — only the holder of Sync/agent.lock runs the daemon
      │ spawns and supervises, --no-restart --no-upgrade --no-browser
      │ forces connectivity options, writes heartbeat every 5 s
      │ publishes a signed manifest on relevant events or after 60 s
      │ USBCableBridge: loopback port per cabled iPhone/iPad → usbmuxd → device :22000;
      │   verified cables get allowedNetworks = cable network only (priority)
      ▼
syncthing serve (pinned v2.1.2, private home, loopback REST + API key)
```

The Mac app never launches Syncthing directly. While it is open it launches the
helper as a child with `--app-session-parent <pid>`; that helper runs until the
app exits, whatever the background-sync preference
([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)). The
login item is the same helper launched by `SMAppService`; it runs only while
background sync is on. When both are alive, an exclusive `flock` on
`Sync/agent.lock` makes one supervise and the other wait, so control passes
from one to the other without two daemons. The app talks REST to whichever
daemon is published. The helper never owns app intent: it reads
`configuration.json`.

The Mac app also embeds `Contents/Helpers/mississipeerctl`, an arm64-only local
CLI ([DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md)). Its
`AgentSyncService` actor shares the app's configuration store, runtime gate and
REST actor code. It observes status and exact file/peer revisions, writes only
explicit pause/resume intent through the locked store, and never starts an
engine. Private revision records live outside synced roots under
`Sync/AgentRevisions/`. No CLI is embedded on iOS.

The separate `EmbeddedSyncthingHarness` project, in PeerSyncKit since DEC-0041 step 6, is
an internal iOS/iPadOS app with a private Go bridge to Syncthing's public `App` lifecycle. It uses its own
container and loopback test configuration, and does not link into the product
targets or use the Mac helper. Its authenticated source and narrow adapter are
recorded by [DEC-0018](../decisions/DEC-0018-ios-syncthing-source-and-harness.md);
runtime evidence remains separate from physical LAN/relay and suspension gates.

## Trust boundary

- Every installation has one Ed25519 identity in an app/helper Keychain access
  group (`DEC-0005`). On a Local Test build the identity is a `0600` file
  instead (`DEC-0009`).
- Pairing exchanges a `mississipeer://pair` envelope; a share is offered as a
  signed `mississipeer://share` invite and accepted with a signed join proof
  carried in a Syncthing pending-folder label.
- Peers publish signed status manifests into a hidden control folder. Manifests
  contain opaque IDs, counts, and health — never absolute paths (`DEC-0006`).
- A cable is only another path for the same transport. The helper's
  `USBCableBridge` forwards a loopback port through `usbmuxd`, and Syncthing's TLS
  device-ID check runs end to end through it. A TLS probe that verifies the peer's
  certificate decides which device a cable belongs to; that device is then limited to
  the cable network while it lasts. The probe admits no peer
  ([DEC-0037](../decisions/DEC-0037-usb-cable-sync.md)).
- Syncthing itself is the transport. Its device IDs are daemon-enforced; the
  installation identity is self-declared. The gap between the two is the known
  first-claim window (`DEC-0010`).

## Stores and ownership

| Store | Writer | Reader | Notes |
| --- | --- | --- | --- |
| `Sync/configuration.json` (+`.backup`,`.lock`) | App + explicit CLI pause/resume (helper preserves unmodelled keys on rewrite) | App + helper + CLI | Versioned, atomic, `0600`, cross-process `flock` |
| `Sync/agent-holds.json` (+`.lock`) | CLI + app (Sync Now) + helper (expiry) | App + helper + CLI | Which agents hold which folder (DEC-0040); versioned, atomic, `0600`, own `flock` |
| `Sync/runtime.json`, `Sync/heartbeat.json` | Helper | App + CLI | Liveness handshake; removed by the owning helper on exit, preserved on login-item disable |
| `Sync/daemon-settings.json`, `Sync/Syncthing/` | Helper | Helper | Private Syncthing home and credentials |
| `Sync/Control/manifests/<uuid>.json` | Helper | App | Signed peer status |
| `Sync/accepted-manifest-sequences.json` | App | App | Replay high-water marks |
| `Sync/AgentRevisions/<digest>.json` | CLI revision-store actor | CLI | Private versioned checkpoints, `0600`; directory `0700`; never peer payloads |
| `Mississipeer.sqlite` | App | App | Media index, playback states, per-device playlists and other auxiliary state |
| App UserDefaults `videoPreviewEnabledLibraryIDs` | App preview actor | App preview actor | Per-folder opt-in, default off |
| `Caches/Mississipeer/VideoPreviews-v1/` | App preview actor | App preview actor | Disposable local video images, 64 MiB cap, outside synced folders |
| `Caches/Mississipeer/RepackagedMedia/` | `RepackagedMediaCache` actor | Player (AVPlayer) | MP4 copies of containers AVPlayer refuses; two most recent kept; never synced (DEC-0036) |
| `Sync/local-test-identity.json` | App/helper | App/helper | Local Test only, `0600` |
| iOS `Documents/Mississipeer/`, `Library/Mississipeer Private/` | Engine (files), coordinator (moves) | Engine, indexer; Files sees only the first | Synced folders; private folders live in the second (DEC-0025, DEC-0033) |

The app never reads, modifies, stops, or shares the home or database of a
separately installed Syncthing (`DEC-0004`).

## Concurrency model

- Long-lived state is actor-isolated: `SyncthingCoordinator`,
  `SyncthingRESTClient`, `SyncthingServiceManager`,
  `SignedManifestRepository`, `SQLiteAppDatabase`,
  `LocalMediaLibraryIndexer`, and `SecurityScopedLibraryAccess`.
- The helper's supervision loop is `HelperSupervisor` (PeerSyncKit's `PeerSyncHelper`). It is a
  class whose process state is guarded by an `NSLock`, as before the move; Mississipeer adds its
  work as passes through a `HelperHost`.
- `EngineEventSource` (PeerSyncKit) is guarded by a lock, so that the coordinator can invalidate
  it without suspending. Its handler runs on the coordinator and checks `isCurrent` after each
  suspension.
- The indexer and coordinator share one `SyncConfigurationStore` actor. The
  indexer gates ingestion/monitoring on persisted registration; UI models further
  gate browsing/playback on `SyncSnapshot`. Historical index/resume data is
  retained when disconnected. On iOS, it materializes media-library bindings
  only for configured folders inside `ManagedFolderRoot`; it does not accept
  arbitrary local paths. The coordinator rescans after a joined folder finishes
  syncing.
- `MediaPreviewCache` is also actor-isolated. The indexer sends complete media
  catalogues; a serial worker uses the shared library-access actor to extract
  small JPEGs asynchronously. The Library observes preview state via
  `AsyncStream` and receives cached bytes without UI filesystem I/O.
- `DatabasePlaylistManager` uses targeted `SQLiteAppDatabase` playlist methods.
  Playlist edits update the auxiliary snapshot in a transaction and preserve
  media-index and playback-state rows; playlist state is local to this device.
- The coordinator publishes an immutable `SyncSnapshot` to `AsyncStream`
  subscribers; UI view models never touch the daemon directly. View models drop
  snapshots that change nothing they show, and the iPhone/iPad folder browser sorts
  off the main thread, so a running sync never holds up scrolling
  ([DEC-0039](../decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md)).
  Per-file download progress travels apart from the snapshot, to a small
  `TransferProgressModel` that only progress views observe. Neither the coordinator's
  refresh nor the helper's supervision loop walks a folder's files; conflict counts are
  counted in the background ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)).
- `AppContainer` hands every view model a `PrivacyFilteredSyncEngine` actor, not
  the coordinator: while the main-actor `PrivateModeLock` is locked, private
  folders are dropped from each snapshot, and with them their media libraries
  (DEC-0033). The lock starts locked and re-emits the last snapshot on each change.
- The CLI's `AgentSyncService` and `AgentSyncRevisionStore` are separate actors.
  They publish redacted JSON observations; UI still uses only `SyncSnapshot`.
- Cross-process file access to `configuration.json` is serialized with an
  advisory `flock`, not with an in-process lock alone.
- Filesystem events are coalesced by a 1 s trailing debounce before the indexer
  rescans (macOS). iOS rescans a library when its synced folder finishes
  pulling.
- The helper guards its child-process handle with an `NSLock` because its signal
  source runs on the main queue while supervision runs in an async context.
- `USBCableBridge` is an actor holding the cable routes and verified identities. Its
  blocking socket work runs on its own threads (one usbmuxd listener, two pump
  threads per forwarded connection, one thread per identity probe), each guarded by an
  `NSLock`; listener events reach the actor in order through an `AsyncStream`.

## Platform boundary

- macOS 13+, Apple silicon only, Developer ID + notarization (`DEC-0002`).
- iOS/iPadOS 17+, App Store. Shared identity, models, persistence, and decoding
  compile. The production target statically links the authenticated
  `SyncthingBridge` and injects `EmbeddedSyncthingRuntimeManager` (DEC-0020),
  but nothing enables it yet: there is no QR scanner and no pairing or folder
  management on iOS. Scene phases map to foreground intent with `.inactive`
  ignored, and stored container paths are rebased on read
  ([DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)).
  The isolated harness passed its source/build/host/Simulator gate and private
  bidirectional loopback transfers with process relaunch on iPhone and iPad
  Simulators. Physical acceptance is pending.
- The shell has three sections, Folders, Media, and Settings
  ([DEC-0022](../decisions/DEC-0022-resilio-style-app-shell.md)). The Mac
  sidebar adds a large + panel above them. iPhone and compact iPad windows use
  tabs; a full-width iPad uses a sidebar split view. The iOS app supports
  multiple windows.
- **Planned** ([DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md)):
  the iOS app will run Syncthing in-process as a full peer. There is no helper or
  login item on iOS; the app process will own the daemon, and sync will run only
  while iOS lets the app run.
- Shared code lives in `Mississipeer/Shared/` so both app platforms and the
  helper target compile the same rules. There is no `#if canImport`; platform
  splits use `#if os(...)` and one `#available` check.

## Primary flows

**Open the Mac app.** The coordinator launches the app-session helper and
ensures the `mississipeer-control-<uuid>` folder exists. Once the helper holds
the supervisor lock, it starts the pinned daemon, validates it, and begins
heartbeating. The coordinator's event loop retries with backoff until the
daemon answers.

**Keep syncing after quit.** The app writes `backgroundSyncEnabled` and
registers the login item through `SMAppService`. That helper waits on the lock
while the app is open and takes over when the app quits.

**Pair two Macs.** One side shows a `mississipeer://pair` envelope (QR or
paste). The other decodes it, refuses self-pairing and identity conflicts, and
persists a paired device; discovered devices are accepted explicitly and pinned
on first signed manifest.

**Share a folder.** The source mints a share with two signed invites
(read-only/read-write); the recipient joins with a signed proof; the source's
`ShareEnrollmentEngine` verifies the proof from the pending-folder label and activates
the enrollment. On a Mac the helper runs that engine, and on iPhone and iPad the
coordinator runs it only while the app is in the foreground (DEC-0029). Read-only is
policy-mapped to Syncthing `receiveonly`, not a daemon ACL.

**Refresh status.** The coordinator long-polls Syncthing events, reconciles app
intent into daemon config, folds folder/device/manifest state into a
`SyncSnapshot`, and publishes it on every change.

## Where to go next

- [systems/sync-engine.md](../systems/sync-engine.md) — REST, events, snapshot.
- [systems/agent-sync.md](../systems/agent-sync.md) — local CLI and exact revision acknowledgements.
- [systems/helper-daemon.md](../systems/helper-daemon.md) — process supervision.
- [systems/trust-and-manifests.md](../systems/trust-and-manifests.md) — identity, pairing, shares, manifests.
- [systems/persistence.md](../systems/persistence.md) — SQLite and configuration.
- [systems/media-library.md](../systems/media-library.md) — indexing and playback.
- [systems/platform-and-release.md](../systems/platform-and-release.md) — bootstrap, signing, validation.
